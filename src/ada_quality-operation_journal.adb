with Ada.Streams;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Interfaces;
with Ada_Quality.Operation_Records;

package body Ada_Quality.Operation_Journal is
   use Ada.Strings.Unbounded;
   Maximum_Reason_Length : constant := 512;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_64;
   use type O.Operation_State;
   use type O.Fencing_Token;
   use type O.Lease_Instant;
   use type O.Worker_Id;
   use type O.Request_Digest;
   LF : constant Character := ASCII.LF;

   procedure Require (Condition : Boolean; Detail : String) is
   begin
      if not Condition then raise Invalid_Journal with Detail; end if;
   end Require;

   function Number (Value : Interfaces.Unsigned_64) return String is
     (Ada.Strings.Fixed.Trim (Value'Image, Ada.Strings.Both));

   procedure Frame (Hash : in out CryptoLib.Hashes.SHA256_Context; Text : String) is
      Size : constant Interfaces.Unsigned_64 := Interfaces.Unsigned_64 (Text'Length);
      Prefix : Ada.Streams.Stream_Element_Array (1 .. 8);
      Bytes : Ada.Streams.Stream_Element_Array (1 .. 4_096);
      Used : Ada.Streams.Stream_Element_Offset := 0;
   begin
      for Index in Prefix'Range loop
         Prefix (Index) := Ada.Streams.Stream_Element
           (Interfaces.Shift_Right (Size, Natural (8 - Index) * 8) and 255);
      end loop;
      CryptoLib.Hashes.Update (Hash, Prefix);
      for Byte of Text loop
         Used := Used + 1;
         Bytes (Used) := Character'Pos (Byte);
         if Used = Bytes'Last then
            CryptoLib.Hashes.Update (Hash, Bytes);
            Used := 0;
         end if;
      end loop;
      if Used > 0 then CryptoLib.Hashes.Update (Hash, Bytes (1 .. Used)); end if;
   end Frame;

   function Finish (Hash : in out CryptoLib.Hashes.SHA256_Context) return Digest_Value is
      Bytes : constant CryptoLib.Hashes.SHA256_Digest := CryptoLib.Hashes.Finalize (Hash);
      Hex : constant String := "0123456789abcdef";
      Result : Digest_Value := (Present => True, Hex => [others => '0']);
      Index : Positive := 1;
   begin
      for Byte of Bytes loop
         Result.Hex (Index) := Hex (Natural (Byte) / 16 + 1);
         Result.Hex (Index + 1) := Hex (Natural (Byte) mod 16 + 1);
         Index := Index + 2;
      end loop;
      return Result;
   end Finish;

   procedure Add_Row (Hash : in out CryptoLib.Hashes.SHA256_Context; Row : P.Entity) is
   begin
      Frame (Hash, Number (Interfaces.Unsigned_64 (Row.Id)));
      Frame (Hash, Number (Interfaces.Unsigned_64 (Row.Parent_Id)));
      Frame (Hash, P.S (Row.Kind));
      Frame (Hash, P.S (Row.State));
      Frame (Hash, P.S (Row.Payload));
      Frame (Hash, (if Row.Active then "true" else "false"));
   end Add_Row;

   function Hash_Event (Row : P.Entity) return Event_Digest is
      Hash : CryptoLib.Hashes.SHA256_Context;
   begin
      Require (P.S (Row.Payload)'Length <= Operation_Records.Maximum_Payload_Bytes,
               "operation event exceeds its payload limit");
      CryptoLib.Hashes.Initialize_SHA256 (Hash);
      Frame (Hash, "ada-quality-assessment-journal-v1");
      Add_Row (Hash, Row);
      return Event_Digest (Finish (Hash));
   end Hash_Event;

   function Prepared (Event : P.Entity; Operation, Run : Positive; Request : O.Request_Digest) return Head is
      Result : Head;
   begin
      Require (O.Is_Present (Request) and then Event.Parent_Id = Operation and then Event.Active
               and then P.S (Event.Kind) = "prepared-v1" and then P.S (Event.State) = "prepared"
               and then P.S (Event.Payload) = Operation_Records.Prepared_Event (Run, Request),
               "invalid initial operation event");
      Result.Last_Event := Event.Id;
      Result.Last_Hash := Hash_Event (Event);
      Result.Operation := Operation;
      Result.Run := Run;
      Result.Request := Request;
      return Result;
   end Prepared;

   function Leased (State : O.Operation_State) return Boolean is (State in O.Running | O.Recovering);

   function Acquiring (From, Into : O.Operation_State) return Boolean is
     ((From = O.Prepared and then Into = O.Running) or else (From = O.Interrupted and then Into = O.Recovering));

   procedure Check_Head_Bindings (Value : Head) is
   begin
      Require (Value.Last_Event > 0 and then Value.Last_Hash.Present, "operation head has no event binding");
      Require (Value.Operation > 0 and then Value.Run > 0 and then O.Is_Present (Value.Request),
               "operation head has no immutable allocation binding");
      Require (Value.Outcome.Present = O.Is_Terminal (Value.State), "terminal operation has no exact outcome");
   end Check_Head_Bindings;

   procedure Check_Lease (Value : Head) is
   begin
      Require (Value.Fence > 0 and then O.Is_Present (Value.Owner) and then Value.At_Time > 0,
               "operation head has no lease owner");
      Require (Value.Until_Time > Value.At_Time, "operation head has no future lease deadline");
      Require (Value.Until_Time - Value.At_Time <= Maximum_Lease_Milliseconds,
               "operation head exceeds the maximum lease duration");
   end Check_Lease;

   procedure Check_Head_Time (Value : Head) is
   begin
      if Value.State = O.Prepared then
         Require (Value.Fence = 0 and then Value.At_Time = 0, "prepared operation claims prior ownership");
      else
         Require (Value.At_Time > 0, "operation event has no authoritative clock sample");
         if Value.State /= O.Cancelled then
            Require (Value.Fence > 0, "operation lost its ownership generation");
         end if;
      end if;
   end Check_Head_Time;

   procedure Check_Head (Value : Head) is
   begin
      Check_Head_Bindings (Value);
      Check_Head_Time (Value);
      if Leased (Value.State) then
         Check_Lease (Value);
      else
         Require (not O.Is_Present (Value.Owner) and then Value.Until_Time = 0,
                  "unowned operation retains a lease");
      end if;
   end Check_Head;

   function Failure_Reason (Name, Message : String) return String is
      Buffer : String (1 .. Maximum_Reason_Length);
      Last : Natural := 0;

      procedure Append (Text : String) is
      begin
         for C of Text loop
            exit when Last = Buffer'Last;
            Last := Last + 1;
            Buffer (Last) := (if C in ' ' .. '~' then C else ' ');
         end loop;
      end Append;
   begin
      Append (Name);
      if Message /= "" then
         Append (": ");
         Append (Message);
      end if;
      return Buffer (1 .. Last);
   end Failure_Reason;

   procedure Check_Event_Identity
     (Previous : Head; Event_Id : Positive; Worker : O.Worker_Id; At_Time : O.Lease_Instant; Reason : String) is
   begin
      Require (Event_Id > Previous.Last_Event and then At_Time > 0 and then At_Time >= Previous.At_Time,
               "operation event identity or clock regressed");
      Require (O.Is_Present (Worker), "operation event has no worker identity");
      Require (Reason'Length <= Maximum_Reason_Length and then (for all Byte of Reason => Byte in ' ' .. '~'),
               "invalid operation event reason");
   end Check_Event_Identity;

   procedure Check_Renewal
     (Previous : Head; Into : O.Operation_State; Worker : O.Worker_Id; At_Time, Until_Time : O.Lease_Instant) is
   begin
      Require (Leased (Previous.State) and then Into = Previous.State and then Worker = Previous.Owner,
               "renewal does not own the current lease");
      Require (At_Time < Previous.Until_Time and then Until_Time > Previous.Until_Time,
               "renewal does not extend a live lease");
   end Check_Renewal;

   procedure Check_Current_Owner
     (Previous : Head; Into : O.Operation_State; Worker : O.Worker_Id; At_Time : O.Lease_Instant;
      Reason : String; Renew : Boolean) is
   begin
      if not Leased (Previous.State) then return; end if;
      if At_Time >= Previous.Until_Time then
         Require (not Renew and then Into = O.Interrupted and then Reason = "lease_expired",
                  "expired ownership cannot publish or resume");
      else
         Require (Worker = Previous.Owner, "operation event belongs to another worker");
      end if;
   end Check_Current_Owner;

   procedure Check_Outcome (Into : O.Operation_State; Reason : String; Outcome : Evidence_Digest) is
   begin
      Require (Outcome.Present = O.Is_Terminal (Into), "operation terminal evidence is missing or premature");
      if Into in O.Interrupted | O.Failed | O.Cancelled then
         Require (Reason /= "", "operation failure or interruption has no reason");
      end if;
   end Check_Outcome;

   procedure Check_Resumption (Previous, Result : Head; Is_Acquiring, Renew : Boolean) is
   begin
      if Leased (Result.State) and then not Is_Acquiring and then not Renew then
         Require (Result.Until_Time = Previous.Until_Time, "resumption changed its lease without renewal");
      end if;
   end Check_Resumption;

   function Next_Head
     (Previous : Head; Event_Id : Positive; Into : O.Operation_State; Worker : O.Worker_Id;
      At_Time, Until_Time : O.Lease_Instant; Reason : String; Outcome : Evidence_Digest; Renew : Boolean) return Head
   is
      Result : Head := Previous;
      Empty_Worker : O.Worker_Id;
      Is_Acquiring : constant Boolean := Acquiring (Previous.State, Into);
   begin
      Check_Head (Previous);
      Check_Event_Identity (Previous, Event_Id, Worker, At_Time, Reason);
      if Renew then
         Check_Renewal (Previous, Into, Worker, At_Time, Until_Time);
      else
         Require (O.Transition_Allowed (Previous.State, Into), "unsupported operation lifecycle transition");
      end if;
      Check_Current_Owner (Previous, Into, Worker, At_Time, Reason, Renew);
      if Is_Acquiring then Result.Fence := O.Next_Fence (Previous.Fence); end if;
      Result.State := Into;
      Result.At_Time := At_Time;
      Result.Until_Time := Until_Time;
      Result.Last_Event := Event_Id;
      Result.Outcome := Outcome;
      Result.Owner := (if Into in O.Running | O.Recovering then Worker else Empty_Worker);
      Check_Outcome (Into, Reason, Outcome);
      Check_Resumption (Previous, Result, Is_Acquiring, Renew);
      Check_Head (Result);
      return Result;
   exception
      when O.Invalid_Request => raise Invalid_Journal with "operation fencing generation exhausted";
   end Next_Head;

   function Make_Event
     (Previous : Head; Event_Id, Operation, Run : Positive; Request : O.Request_Digest;
      Into : O.Operation_State; Worker : O.Worker_Id; At_Time, Until_Time : O.Lease_Instant;
      Reason : String := ""; Outcome : Evidence_Digest := No_Evidence; Renew : Boolean := False) return P.Entity
   is
      Next : constant Head := Next_Head (Previous, Event_Id, Into, Worker, At_Time, Until_Time, Reason, Outcome, Renew);
      Payload : constant String := "version=1" & LF & "run=" & Number (Interfaces.Unsigned_64 (Run)) & LF
        & "request_sha256=" & O.Image (Request) & LF & "previous_sha256=" & Previous.Last_Hash.Hex & LF
        & "fence=" & Number (Interfaces.Unsigned_64 (Next.Fence)) & LF & "worker=" & O.Image (Worker) & LF
        & "at_ms=" & Number (Interfaces.Unsigned_64 (At_Time)) & LF
        & "until_ms=" & Number (Interfaces.Unsigned_64 (Until_Time)) & LF & "reason=" & Reason & LF
        & "outcome_sha256=" & (if Outcome.Present then Outcome.Hex else "");
   begin
      Require (Operation = Previous.Operation and then Run = Previous.Run and then Request = Previous.Request,
               "operation event belongs to another immutable allocation");
      return (Id => Event_Id, Parent_Id => Operation, Kind => P.WW (if Renew then "renewed-v1" else "state-v1"),
              State => P.WW (O.Image (Into)), Payload => P.WW (Payload), Active => True);
   end Make_Event;

   function Parse_Number (Text : String) return Interfaces.Unsigned_64 is
   begin
      Require (Text'Length in 1 .. 20 and then (for all Byte of Text => Byte in '0' .. '9'), "invalid journal count");
      declare
         Result : constant Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Value (Text);
      begin
         Require (Number (Result) = Text, "noncanonical journal count");
         return Result;
      end;
   exception
      when Constraint_Error => raise Invalid_Journal with "journal count overflow";
   end Parse_Number;

   function Read_Digest (Text : String) return Digest_Value is
   begin
      if Text = "" then return (others => <>); end if;
      Require (Text'Length = 64 and then (for all Byte of Text => Byte in '0' .. '9' | 'a' .. 'f'),
               "invalid journal digest");
      return (Present => True, Hex => Text);
   end Read_Digest;

   function Apply
     (Previous : Head; Event : P.Entity; Operation, Run : Positive; Request : O.Request_Digest) return Head
   is
      Payload : constant String := P.S (Event.Payload);
      State : O.Operation_State;
      Worker : O.Worker_Id;
      use type P.Entity;
   begin
      Require (Payload'Length <= Operation_Records.Maximum_Payload_Bytes
               and then O.Parse_State (P.S (Event.State), State)
               and then O.Parse_Worker_Id (P.Field (Payload, "worker"), Worker)
               and then P.S (Event.Kind) in "state-v1" | "renewed-v1", "unsupported operation journal event");
      declare
         At_Time : constant O.Lease_Instant := O.Lease_Instant (Parse_Number (P.Field (Payload, "at_ms")));
         Until_Time : constant O.Lease_Instant := O.Lease_Instant (Parse_Number (P.Field (Payload, "until_ms")));
         Outcome : constant Evidence_Digest := Evidence_Digest (Read_Digest (P.Field (Payload, "outcome_sha256")));
         Renew : constant Boolean := P.S (Event.Kind) = "renewed-v1";
         Reason : constant String := P.Field (Payload, "reason");
         Expected : constant P.Entity := Make_Event
           (Previous, Event.Id, Operation, Run, Request, State, Worker, At_Time, Until_Time, Reason, Outcome, Renew);
         Result : Head := Next_Head (Previous, Event.Id, State, Worker, At_Time, Until_Time, Reason, Outcome, Renew);
      begin
         Require (Event = Expected, "operation event is not a canonical append of its exact predecessor");
         Result.Last_Hash := Hash_Event (Event);
         return Result;
      end;
   end Apply;

   function Encode (Value : Head) return String is
   begin
      Check_Head (Value);
      return "v1|" & O.Image (Value.State) & "|" & Number (Interfaces.Unsigned_64 (Value.Fence)) & "|"
        & (if O.Is_Present (Value.Owner) then O.Image (Value.Owner) else "") & "|"
        & Number (Interfaces.Unsigned_64 (Value.At_Time)) & "|"
        & Number (Interfaces.Unsigned_64 (Value.Until_Time)) & "|"
        & Number (Interfaces.Unsigned_64 (Value.Last_Event)) & "|" & Value.Last_Hash.Hex & "|"
        & (if Value.Outcome.Present then Value.Outcome.Hex else "") & "|"
        & Number (Interfaces.Unsigned_64 (Value.Operation)) & "|" & Number (Interfaces.Unsigned_64 (Value.Run)) & "|"
        & O.Image (Value.Request);
   end Encode;

   type Head_Fields is array (1 .. 12) of Unbounded_String;

   function Split_Head (Text : String; Fields : out Head_Fields) return Boolean is
      Count : Natural := 0;
      First : Positive := Text'First;
   begin
      Fields := [others => Null_Unbounded_String];
      if Text'Length not in 1 .. 1_024 then return False; end if;
      for Index in Text'First .. Text'Last + 1 loop
         if Index > Text'Last or else Text (Index) = '|' then
            Count := Count + 1;
            if Count > Fields'Last then return False; end if;
            Fields (Count) := To_Unbounded_String (Text (First .. Index - 1));
            First := Index + 1;
         end if;
      end loop;
      return Count = Fields'Last and then Fields (1) = "v1";
   end Split_Head;

   function Read_Head (Fields : Head_Fields) return Head is
      Result : Head;
   begin
      Require (O.Parse_State (To_String (Fields (2)), Result.State), "unsupported operation head state");
      if Length (Fields (4)) > 0 then
         Require (O.Parse_Worker_Id (To_String (Fields (4)), Result.Owner), "unsupported operation head worker");
      end if;
      Result.Fence := O.Fencing_Token (Parse_Number (To_String (Fields (3))));
      Result.At_Time := O.Lease_Instant (Parse_Number (To_String (Fields (5))));
      Result.Until_Time := O.Lease_Instant (Parse_Number (To_String (Fields (6))));
      Result.Last_Event := Natural (Parse_Number (To_String (Fields (7))));
      Result.Last_Hash := Event_Digest (Read_Digest (To_String (Fields (8))));
      Result.Outcome := Evidence_Digest (Read_Digest (To_String (Fields (9))));
      Result.Operation := Natural (Parse_Number (To_String (Fields (10))));
      Result.Run := Natural (Parse_Number (To_String (Fields (11))));
      Require (O.Parse_Request_Digest (To_String (Fields (12)), Result.Request), "invalid head request binding");
      return Result;
   end Read_Head;

   function Decode (Text : String; Value : out Head) return Boolean is
      Fields : Head_Fields;
   begin
      Value := (others => <>);
      if not Split_Head (Text, Fields) then return False; end if;
      declare
         Result : constant Head := Read_Head (Fields);
      begin
         if Encode (Result) /= Text then return False; end if;
         Value := Result;
      end;
      return True;
   exception
      when Constraint_Error | Invalid_Journal | O.Invalid_Request => return False;
   end Decode;

   procedure Begin_Evidence (Context : out Evidence_Context; Request : O.Request_Digest) is
   begin
      Context.Active := False;
      Context.Rows := 0;
      Require (O.Is_Present (Request), "evidence has no request binding");
      CryptoLib.Hashes.Initialize_SHA256 (Context.Hash);
      Frame (Context.Hash, "ada-quality-assessment-outcome-v1");
      Frame (Context.Hash, O.Image (Request));
      Context.Active := True;
   end Begin_Evidence;

   procedure Add_Evidence (Context : in out Evidence_Context; Table : String; Row : P.Entity) is
   begin
      Require (Context.Active and then Context.Rows < Natural'Last,
               "evidence context is absent, finalized or exhausted");
      Require (Table in "assessment_runs" | "indicator_results" | "measurements" | "findings"
                | "tool_executions" | "assessment_events", "unsupported operation evidence table");
      Frame (Context.Hash, Table);
      Add_Row (Context.Hash, Row);
      Context.Rows := Context.Rows + 1;
   end Add_Evidence;

   function End_Evidence (Context : in out Evidence_Context) return Evidence_Digest is
   begin
      Require (Context.Active and then Context.Rows > 0, "evidence context is absent, empty or finalized");
      Context.Active := False;
      return Evidence_Digest (Finish (Context.Hash));
   end End_Evidence;
end Ada_Quality.Operation_Journal;
