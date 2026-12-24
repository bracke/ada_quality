with Ada.Calendar;
with Ada.Exceptions;
with Ada.Calendar.Conversions;
with Ada.Finalization;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada_Quality.Operation_Records;
with Ada_Quality.Operation_Journal;
with Ada_Quality.Operation_Validation;
with Ada_Quality.Persistence;
with Ada_Quality.Resource_Limits;
with Ada_Quality.Storage.Assessment_Publication;
with Database.Predicates;
with Database.Transactions;
with GNAT.Semaphores;
with Interfaces.C;

package body Ada_Quality.Storage.Operations is
   use Ada.Strings.Unbounded;
   use Ada_Quality.Persistence;
   use type O.Validation_Code;
   use type O.Assessment_Scope;
   use type O.Request_Digest;
   use type O.Manifest_Digest;
   use type O.Operation_State;
   use type O.Fencing_Token;
   use type O.Lease_Instant;
   use type O.Worker_Id;
   use type Types.Assessment_Status;
   package C renames Ada_Quality.Operation_Records;
   package J renames Ada_Quality.Operation_Journal;
   package V renames Ada_Quality.Operation_Validation;

   type Mutation is (Acquire, Extend, Restart, Relinquish, Cancel_Work, Fail_Work, Publish_Work);
   function Change
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id; Fence : O.Fencing_Token;
      Action : Mutation; Seconds : Lease_Seconds := 60; Reason : String := "";
      Value : Types.Assessment := (others => <>)) return Snapshot;

   type Operation_Guard (Control : not null access GNAT.Semaphores.Binary_Semaphore; Wait : Boolean) is
     new Ada.Finalization.Limited_Controlled with record
      Acquired : Boolean := False;
   end record;
   overriding procedure Initialize (Self : in out Operation_Guard);
   overriding procedure Finalize (Self : in out Operation_Guard);

   overriding procedure Initialize (Self : in out Operation_Guard) is
   begin
      --  Controlled initialization and finalization defer task abort, so an
      --  aborted caller cannot strand a successfully acquired local guard.
      if Self.Wait then
         Self.Control.Seize;
         Self.Acquired := True;
         return;
      end if;
      select
         Self.Control.Seize;
         Self.Acquired := True;
      else
         null;
      end select;
      if not Self.Acquired then raise Operation_Busy with "another operation call owns this handle"; end if;
   end Initialize;

   overriding procedure Finalize (Self : in out Operation_Guard) is
   begin
      if Self.Acquired then Self.Control.Release; end if;
   end Finalize;

   function Identity (Item : in out Store; Tx : in out Database.Transactions.Transaction) return String is
      Row : Entity;
   begin
      Require_OK (Entity_Tables.Find (Tx, Item.DB, Item.Schemas (Metadata_Table), 1, Row), "read database identity");
      if not Metadata_Row_Is_Valid (Row)
        or else S (Row.Payload) /= Ada.Strings.Fixed.Trim (Current_Schema_Version'Image, Ada.Strings.Both)
      then
         raise Storage_Error with "unsupported or invalid operation database metadata";
      end if;
      return Ada_Quality.Persistence.Database_Identity (Row);
   end Identity;

   function Read_Identity (Item : in out Store) return String is
      Tx : Database.Transactions.Transaction;
   begin
      if not Item.Opened then raise Storage_Error with "database is not open"; end if;
      begin
         Database.Transactions.Begin_Read (Item.DB, Tx);
         declare
            Result : constant String := Identity (Item, Tx);
         begin
            Require_OK (Database.Transactions.Commit (Tx), "complete operation database identity read");
            return Result;
         end;
      exception
         when others =>  --  AQ: audited exception boundary
            if Database.Transactions.Is_Active (Tx) then Database.Transactions.Rollback (Tx); end if;
            raise;
      end;
   end Read_Identity;

   function Database_Identity (Item : in out Store) return String is
      Guard : Operation_Guard (Item.Operation_Control'Access, False);
      pragma Unreferenced (Guard);
   begin
      return Read_Identity (Item);
   end Database_Identity;

   procedure Connect (Target : in out Store; Path, Expected : String; Reader, Heartbeat : Boolean) is
   begin
      Reconnect (Target, Path, Reader, Heartbeat);
      if Read_Identity (Target) /= Expected then raise Operation_Conflict with "operation database replaced"; end if;
   exception
      when others =>  --  AQ: audited exception boundary
         Close (Target);
         raise;
   end Connect;

   procedure Without_Writer (Item : in out Store; Work : not null access procedure) is
      procedure Restore is
         Guard : Operation_Guard (Item.Operation_Control'Access, True);
         pragma Unreferenced (Guard);
         Expected : constant String := To_String (Item.Detached_Identity);
      begin
         Item.Detached_Identity := Null_Unbounded_String;
         Connect (Item, To_String (Item.Location), Expected, False, False);
      end Restore;
   begin
      declare
         Guard : Operation_Guard (Item.Operation_Control'Access, True);
         pragma Unreferenced (Guard);
         Expected : constant Unbounded_String := To_Unbounded_String (Read_Identity (Item));
      begin
         Close (Item);
         Require_OK (Database.Last_Result (Item.DB), "release assessment writer");
         Item.Detached_Identity := Expected;
      end;
      begin
         Work.all;
      exception
         when others =>  --  AQ: audited exception boundary
            Restore;
            raise;
      end;
      Restore;
   end Without_Writer;

   function Decode
     (Item : in out Store; Tx : in out Database.Transactions.Transaction; Row : Entity) return Snapshot
   is
      Result : Snapshot;
      Run : Entity;
      Head : J.Head;
   begin
      if not Row.Active or else Row.Parent_Id = 0 or else not C.Decode_Request (S (Row.Payload), Result.Request) then
         raise Storage_Error with "invalid immutable assessment operation";
      end if;
      Result.Digest := O.Digest (Result.Request);
      if S (Row.Kind) /= C.Image (C.Key_For (Result.Request)) or else S (Row.State) /= O.Image (Result.Digest) then
         raise Storage_Error with "assessment operation identity mismatch";
      end if;
      Require_OK (Entity_Tables.Find (Tx, Item.DB, Item.Schemas (Assessments_Table), Row.Parent_Id, Run),
                  "read operation assessment allocation");
      if Run.Parent_Id /= Natural (Result.Request.Project) or else S (Run.Kind) /=
        (if Result.Request.Scope = O.Candidate_Source then "candidate-assessment-v1" else "assessment")
        or else Field (S (Run.Payload), "source") /= To_String (Result.Request.Source_Fingerprint)
        or else Field (S (Run.Payload), "policy") /= To_String (Result.Request.Policy_Fingerprint)
      then
         raise Storage_Error with "operation assessment allocation does not match its immutable request";
      end if;
      if not J.Decode (Field (S (Run.Payload), "operation_head"), Head) then
         raise Storage_Error with "operation allocation has no valid journal head";
      end if;
      Result.State := Head.State;
      Result.Fence := Head.Fence;
      Result.Worker := Head.Owner;
      Result.Lease_Expires_At := Head.Until_Time;
      Result.Found := True;
      Result.Run_Id := Row.Parent_Id;
      return Result;
   end Decode;

   function Read_Preparations
     (Item : in out Store; Tx : in out Database.Transactions.Transaction; Database_Id : String)
      return Entity_Vectors.Vector
   is
      Definitions, Events, Runs : Entity_Vectors.Vector;
      Children : V.Child_Tables;
      Rows_Read : Natural := 0;
      Bytes_Read : Natural := 0;

      procedure Account (Row : Entity) is
         Bytes : constant Natural := S (Row.Kind)'Length + S (Row.State)'Length + S (Row.Payload)'Length;
      begin
         Rows_Read := Rows_Read + 1;
         if Rows_Read > Ada_Quality.Resource_Limits.Maximum_Database_Rows
           or else Bytes > Ada_Quality.Resource_Limits.Maximum_Database_Text_Bytes - Bytes_Read
         then
            raise Storage_Error with "operation journal exceeds its resource limits";
         end if;
         Bytes_Read := Bytes_Read + Bytes;
      end Account;

      procedure Load (Table : Positive; Result : in out Entity_Vectors.Vector) is
         Cursor : Entity_Tables.Cursor;
      begin
         Require_OK (Entity_Tables.Scan (Tx, Item.DB, Item.Schemas (Table),
                     Database.Predicates.True_Predicate, Cursor), "load operation journal");
         while Entity_Tables.Has_Element (Cursor) loop
            declare
               Row : constant Entity := Entity_Tables.Element (Cursor);
            begin
               Account (Row);
               Result.Append (Row);
            end;
            Require_OK (Entity_Tables.Next (Tx, Item.DB, Item.Schemas (Table),
                        Database.Predicates.True_Predicate, Cursor), "advance operation journal");
         end loop;
      end Load;
   begin
      Load (Operations_Table, Definitions);
      Load (Operation_Events_Table, Events);
      Load (Assessments_Table, Runs);
      for Table in Children'Range loop Load (Table, Children (Table)); end loop;
      V.Check (Definitions, Events, Runs, Children, Database_Id);
      return Definitions;
   exception
      when Error : V.Invalid_Operation =>
         raise Storage_Error with "invalid assessment operation journal: " & Ada.Exceptions.Exception_Message (Error);
   end Read_Preparations;

   function Find
     (Item : in out Store; Tx : in out Database.Transactions.Transaction; Key : String) return Snapshot
   is
      Result : Snapshot;
      Rows : constant Entity_Vectors.Vector := Read_Preparations (Item, Tx, Identity (Item, Tx));
   begin
      for Row of Rows loop
         if S (Row.Kind) = Key then Result := Decode (Item, Tx, Row); end if;
      end loop;
      return Result;
   end Find;

   function Lookup (Item : in out Store; Operation : O.Operation_Id) return Snapshot is
      Guard : Operation_Guard (Item.Operation_Control'Access, False);
      pragma Unreferenced (Guard);
      Tx : Database.Transactions.Transaction;
   begin
      if not O.Is_Present (Operation) then raise O.Invalid_Request; end if;
      if Length (Item.Detached_Identity) > 0 then
         declare
            Reader : Store;
         begin
            Connect (Reader, To_String (Item.Location), To_String (Item.Detached_Identity), True, False);
            return Lookup (Reader, Operation);
         end;
      end if;
      if not Item.Opened then raise Storage_Error with "database is not open"; end if;
      begin
         Database.Transactions.Begin_Read (Item.DB, Tx);
         declare
            Result : constant Snapshot := Find (Item, Tx, C.Image (C.Key_For (Identity (Item, Tx), Operation)));
         begin
            Require_OK (Database.Transactions.Commit (Tx), "complete assessment operation lookup");
            return Result;
         end;
      exception
         when others =>  --  AQ: audited exception boundary
            if Database.Transactions.Is_Active (Tx) then Database.Transactions.Rollback (Tx); end if;
            raise;
      end;
   end Lookup;

   procedure Check_Project
     (Item : in out Store; Tx : in out Database.Transactions.Transaction; Request : O.Assessment_Request)
   is
      Row : Entity;
      Path, Tags : Unbounded_String;
   begin
      Require_OK (Entity_Tables.Find (Tx, Item.DB, Item.Schemas (Projects_Table), Positive (Request.Project), Row),
                  "read operation project");
      if not Project_Row_Is_Valid (Row) or else not Row.Active or else S (Row.State) /= "registered"
        or else not Decode_Project_Payload (S (Row.Payload), Path, Tags)
        or else Path /= Request.Project_Path
      then
         raise Storage_Error with "assessment operation must bind the active registered project and exact path";
      end if;
   end Check_Project;

   function Allocate
     (Item : in out Store; Tx : in out Database.Transactions.Transaction; Request : O.Assessment_Request)
      return Snapshot
   is
      Operation_Id : constant Positive := Next_Id (Item, Operations_Table);
      Run_Id : constant Positive := Next_Id (Item, Assessments_Table);
      Started_Id : constant Positive := Next_Id (Item, Events_Table);
      Prepared_Id : constant Positive := Next_Id (Item, Operation_Events_Table);
      Digest : constant O.Request_Digest := O.Digest (Request);
      Prepared_Row : constant Entity :=
        (Id => Prepared_Id, Parent_Id => Operation_Id, Kind => WW ("prepared-v1"), State => WW ("prepared"),
         Payload => WW (C.Prepared_Event (Run_Id, Digest)), Active => True);
      Head : constant J.Head := J.Prepared (Prepared_Row, Operation_Id, Run_Id, Digest);
   begin
      Require_OK (Entity_Tables.Insert
        (Tx, Item.DB, Item.Schemas (Assessments_Table),
         (Id => Run_Id, Parent_Id => Natural (Request.Project),
          Kind => WW (if Request.Scope = O.Candidate_Source then "candidate-assessment-v1" else "assessment"),
          State => WW ("running"),
          Payload => WW (Assessment_Payload
            (To_String (Request.Source_Fingerprint), To_String (Request.Policy_Fingerprint), "",
             Started_At => UTC_Now, Operation_Head => J.Encode (Head))),
          Active => False)), "allocate operation assessment");
      Require_OK (Entity_Tables.Insert
        (Tx, Item.DB, Item.Schemas (Events_Table),
         (Id => Started_Id, Parent_Id => Run_Id, Kind => WW ("started"), State => WW ("running"),
          Payload => WW ("assessment allocated by its durable caller operation"), Active => True)),
        "record operation assessment allocation");
      Require_OK (Entity_Tables.Insert
        (Tx, Item.DB, Item.Schemas (Operations_Table),
         (Id => Operation_Id, Parent_Id => Run_Id, Kind => WW (C.Image (C.Key_For (Request))),
          State => WW (O.Image (Digest)), Payload => WW (C.Encode_Request (Request)), Active => True)),
        "persist immutable operation request");
      Require_OK (Entity_Tables.Insert
        (Tx, Item.DB, Item.Schemas (Operation_Events_Table),
         Prepared_Row), "record operation preparation");
      Trigger_Testing_Fault (Item, Assessment_Start_Commit);
      Require_OK (Database.Transactions.Commit (Tx), "commit operation and assessment allocation");
      return (Found => True, Created => True, Request => Request, Digest => Digest, Run_Id => Run_Id, others => <>);
   end Allocate;

   function Prepare_Subject (Item : in out Store; Request : O.Assessment_Request) return Snapshot is
      Guard : Operation_Guard (Item.Operation_Control'Access, False);
      pragma Unreferenced (Guard);
      Tx : Database.Transactions.Transaction;
   begin
      if O.Validate (Request).Code /= O.Valid_Request then raise O.Invalid_Request; end if;
      if not Item.Opened then raise Storage_Error with "database is not open"; end if;
      begin
         Database.Transactions.Begin_Write (Item.DB, Tx);
         if Identity (Item, Tx) /= To_String (Request.Database_Identity) then
            raise Operation_Conflict with "request database identity does not match the authoritative store";
         end if;
         declare
            Existing : constant Snapshot := Find (Item, Tx, C.Image (C.Key_For (Request)));
         begin
            if Existing.Found then
               if Existing.Digest /= O.Digest (Request) then
                  raise Operation_Conflict with "caller operation identity is already bound to another request";
               end if;
               Require_OK (Database.Transactions.Commit (Tx), "complete exact operation replay");
               return Existing;
            end if;
         end;
         Check_Project (Item, Tx, Request);
         declare
            Result : constant Snapshot := Allocate (Item, Tx, Request);
         begin
            return Result;
         end;
      exception
         when others =>  --  AQ: audited exception boundary
            if Database.Transactions.Is_Active (Tx) then Database.Transactions.Rollback (Tx); end if;
            raise;
      end;
   end Prepare_Subject;

   function Prepare (Item : in out Store; Request : O.Assessment_Request) return Snapshot is
   begin
      if Request.Scope /= O.Registered_Source then
         raise Storage_Error with "registered preparation cannot allocate candidate scope";
      end if;
      return Prepare_Subject (Item, Request);
   end Prepare;

   function Prepare_Candidate (Item : in out Store; Request : O.Assessment_Request) return Snapshot is
   begin
      if Request.Scope /= O.Candidate_Source then
         raise Storage_Error with "candidate preparation requires explicit candidate scope";
      end if;
      return Prepare_Subject (Item, Request);
   end Prepare_Candidate;

   function Change
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id; Fence : O.Fencing_Token;
      Action : Mutation; Seconds : Lease_Seconds := 60; Reason : String := "";
      Value : Types.Assessment := (others => <>)) return Snapshot is separate;

   function Claim
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id;
      Seconds : Lease_Seconds := 60) return Snapshot is
     (Change (Item, Operation, Worker, 0, Acquire, Seconds));

   function Renew
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id;
      Fence : O.Fencing_Token; Seconds : Lease_Seconds := 60) return Snapshot is
     (Change (Item, Operation, Worker, Fence, Extend, Seconds));

   function Resume
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id;
      Fence : O.Fencing_Token) return Snapshot is
     (Change (Item, Operation, Worker, Fence, Restart));

   function Interrupt
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id;
      Fence : O.Fencing_Token; Reason : String) return Snapshot is
     (Change (Item, Operation, Worker, Fence, Relinquish, Reason => Reason));

   function Cancel
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id;
      Fence : O.Fencing_Token; Reason : String) return Snapshot is
     (Change (Item, Operation, Worker, Fence, Cancel_Work, Reason => Reason));

   function Fail
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id;
      Fence : O.Fencing_Token; Reason : String) return Snapshot is
     (Change (Item, Operation, Worker, Fence, Fail_Work, Reason => Reason));

   function Publish
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id;
      Fence : O.Fencing_Token; Value : Types.Assessment) return Snapshot is
     (Change (Item, Operation, Worker, Fence, Publish_Work, Value => Value));

   function Is_Managed_Run (Item : in out Store; Run_Id : Positive) return Boolean is
      Guard : Operation_Guard (Item.Operation_Control'Access, False);
      pragma Unreferenced (Guard);
      Tx : Database.Transactions.Transaction;
      Result : Boolean := False;
   begin
      if not Item.Opened then raise Storage_Error with "database is not open"; end if;
      begin
         Database.Transactions.Begin_Read (Item.DB, Tx);
         for Row of Read_Preparations (Item, Tx, Identity (Item, Tx)) loop
            if Row.Parent_Id = Run_Id then Result := True; end if;
         end loop;
         Require_OK (Database.Transactions.Commit (Tx), "complete operation ownership inspection");
         return Result;
      exception
         when others =>  --  AQ: audited exception boundary
            if Database.Transactions.Is_Active (Tx) then Database.Transactions.Rollback (Tx); end if;
            raise;
      end;
   end Is_Managed_Run;
end Ada_Quality.Storage.Operations;
