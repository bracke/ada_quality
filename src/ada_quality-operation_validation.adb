with Ada.Containers.Ordered_Maps;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Strings.Unbounded;
with Ada_Quality.Assessment_Operations;
with Ada_Quality.Operation_Records;
with Ada_Quality.Types;

package body Ada_Quality.Operation_Validation is
   package O renames Ada_Quality.Assessment_Operations;
   package C renames Ada_Quality.Operation_Records;
   use Ada.Strings.Unbounded;
   use type Ada_Quality.Types.Assessment_Status;
   use type O.Assessment_Scope;
   use type O.Operation_State;
   use type O.Request_Digest;
   use type J.Head;
   use type J.Evidence_Digest;

   procedure Require (Condition : Boolean; Detail : String) is
   begin
      if not Condition then raise Invalid_Operation with Detail; end if;
   end Require;

   function Before (Left, Right : P.Entity) return Boolean is (Left.Id < Right.Id);
   package Sorting is new P.Entity_Vectors.Generic_Sorting ("<" => Before);

   function Outcome_For
     (Run : P.Entity; Children : Child_Tables; Head : J.Head) return J.Evidence_Digest
   is
      Context : J.Evidence_Context;
      Base : P.Entity := Run;
      Payload : P.Assessment_Payload_Data;
   begin
      Require (Run.Id = Head.Run and then P.Decode_Assessment_Payload (P.S (Run.Payload), Payload),
               "terminal evidence has no canonical assessment allocation");
      Base.Payload := P.WW (P.Assessment_Payload
        (To_String (Payload.Source_Fingerprint), To_String (Payload.Policy_Fingerprint),
         To_String (Payload.Toolchain_Fingerprint), P.Field (P.S (Run.Payload), "started_at"),
         P.Field (P.S (Run.Payload), "finished_at"), Payload.Lossless));
      J.Begin_Evidence (Context, Head.Request);
      J.Add_Evidence (Context, "assessment_runs", Base);
      for Table in Children'Range loop
         declare
            Selected : P.Entity_Vectors.Vector;
         begin
            for Row of Children (Table) loop
               if Row.Parent_Id = Run.Id
                 and then (Table /= P.Events_Table or else P.S (Row.Kind) /= "alias")
               then
                  Selected.Append (Row);
               end if;
            end loop;
            Sorting.Sort (Selected);
            for Row of Selected loop J.Add_Evidence (Context, P.Decode (P.Table_Name (Table)), Row); end loop;
         end;
      end loop;
      return J.End_Evidence (Context);
   end Outcome_For;

   procedure Check_Request (Row : P.Entity; Database_Identity : String; Request : out O.Assessment_Request) is
   begin
      Require (Row.Active and then Row.Parent_Id > 0 and then C.Decode_Request (P.S (Row.Payload), Request),
               "invalid immutable operation request");
      Require (To_String (Request.Database_Identity) = Database_Identity, "operation database binding mismatch");
      Require (P.S (Row.Kind) = C.Image (C.Key_For (Request)) and then P.S (Row.State) = O.Image (O.Digest (Request)),
               "operation caller identity or immutable request digest mismatch");
   end Check_Request;

   procedure Check_Allocation (Run : P.Entity; Request : O.Assessment_Request; Head : out J.Head) is
      Payload : P.Assessment_Payload_Data;
      State : Ada_Quality.Types.Assessment_Status;
   begin
      Require (P.Decode_Assessment_Row (Run, Payload, State), "operation allocation is not canonical");
      Require (Run.Parent_Id = Natural (Request.Project) and then Payload.Started_At.Present,
               "operation does not own its assessment allocation");
      Require (P.S (Run.Kind) =
                 (if Request.Scope = O.Candidate_Source then "candidate-assessment-v1" else "assessment"),
               "operation source scope differs from its assessment allocation");
      Require (Payload.Source_Fingerprint = Request.Source_Fingerprint
               and then Payload.Policy_Fingerprint = Request.Policy_Fingerprint,
               "operation source or policy differs from its allocation");
      Require (J.Decode (To_String (Payload.Operation_Head), Head), "operation has no valid redundant journal head");
      Require (Head.Run = Run.Id and then Head.Request = O.Digest (Request), "operation head binds another request");
   end Check_Allocation;

   procedure Check_Unpublished (Run : P.Entity; Children : Child_Tables) is
   begin
      for Table in P.Indicator_Results_Table .. P.Executions_Table loop
         for Row of Children (Table) loop
            Require (Row.Parent_Id /= Run.Id, "unpublished operation has partially published quality evidence");
         end loop;
      end loop;
   end Check_Unpublished;

   procedure Check_Completed
     (Run : P.Entity; Request : O.Assessment_Request; State : Ada_Quality.Types.Assessment_Status) is
   begin
      Require (State = Ada_Quality.Types.Assessment_Completed and then Run.Active,
               "completed operation has no completed assessment");
      Require (P.Field (P.S (Run.Payload), "toolchain") = To_String (Request.Toolchain_Fingerprint),
               "completed operation has different toolchain evidence");
   end Check_Completed;

   procedure Check_Terminal_State (Run : P.Entity; Head : J.Head; State : Ada_Quality.Types.Assessment_Status) is
   begin
      Require (not Run.Active, "failed or cancelled operation is presented as current quality evidence");
      if Head.State = O.Cancelled then
         Require (State = Ada_Quality.Types.Assessment_Interrupted, "cancelled operation has published quality");
      else
         Require (State in Ada_Quality.Types.Assessment_Interrupted | Ada_Quality.Types.Assessment_Invalid,
                  "failed operation has no explicit failed assessment disposition");
      end if;
   end Check_Terminal_State;

   procedure Check_Result
     (Run : P.Entity; Request : O.Assessment_Request; Head : J.Head; Children : Child_Tables)
   is
      Payload : P.Assessment_Payload_Data;
      State : Ada_Quality.Types.Assessment_Status;
   begin
      Require (P.Decode_Assessment_Row (Run, Payload, State), "operation assessment row is malformed");
      case Head.State is
         when O.Completed => Check_Completed (Run, Request, State);
         when O.Failed | O.Cancelled => Check_Terminal_State (Run, Head, State);
         when O.Prepared | O.Running | O.Interrupted | O.Recovering =>
            Require (State = Ada_Quality.Types.Assessment_Running and then not Run.Active,
                     "unpublished operation has a terminal assessment");
      end case;
      if O.Is_Terminal (Head.State) then
         Require (Outcome_For (Run, Children, Head) = Head.Outcome, "terminal operation evidence changed");
      end if;
      if State in Ada_Quality.Types.Assessment_Running | Ada_Quality.Types.Assessment_Interrupted then
         Check_Unpublished (Run, Children);
      end if;
   end Check_Result;

   procedure Check
     (Definitions, Events, Runs : P.Entity_Vectors.Vector; Children : Child_Tables; Database_Identity : String)
   is
      type Binding is record
         Request : O.Assessment_Request;
         Run_Position : Positive;
         Expected, Replayed : J.Head;
         Seen : Boolean := False;
      end record;
      package Bindings is new Ada.Containers.Ordered_Maps (Positive, Binding);
      package Positions is new Ada.Containers.Ordered_Maps (Positive, Positive);
      package Keys is new Ada.Containers.Indefinite_Ordered_Sets (String);
      By_Id : Bindings.Map;
      By_Run, Claimed_Runs : Positions.Map;
      Caller_Keys : Keys.Set;
      Ordered_Events : P.Entity_Vectors.Vector := Events;
      Last_Event : Natural := 0;

      procedure Definition (Row : P.Entity) is
         Request : O.Assessment_Request;
         Stored : J.Head;
      begin
         Check_Request (Row, Database_Identity, Request);
         Require (not By_Id.Contains (Row.Id) and then not Caller_Keys.Contains (P.S (Row.Kind)),
                  "duplicate operation or caller identity");
         Require (not Claimed_Runs.Contains (Row.Parent_Id) and then By_Run.Contains (Row.Parent_Id),
                  "duplicate or missing operation assessment allocation");
         Check_Allocation (Runs (By_Run (Row.Parent_Id)), Request, Stored);
         Require (Stored.Operation = Row.Id, "operation head belongs to another operation");
         By_Id.Insert (Row.Id, (Request, By_Run (Row.Parent_Id), Stored, (others => <>), False));
         Claimed_Runs.Insert (Row.Parent_Id, Row.Id);
         Caller_Keys.Insert (P.S (Row.Kind));
      end Definition;

      procedure Event (Row : P.Entity) is
         Value : Binding;
      begin
         Require (Row.Id > Last_Event and then By_Id.Contains (Row.Parent_Id),
                  "duplicate event identity or orphaned operation history");
         Last_Event := Row.Id;
         Value := By_Id (Row.Parent_Id);
         if Value.Seen then
            Value.Replayed := J.Apply
              (Value.Replayed, Row, Row.Parent_Id, Runs (Value.Run_Position).Id, O.Digest (Value.Request));
         else
            Value.Replayed := J.Prepared (Row, Row.Parent_Id, Runs (Value.Run_Position).Id, O.Digest (Value.Request));
            Value.Seen := True;
         end if;
         By_Id.Replace (Row.Parent_Id, Value);
      end Event;
   begin
      for Index in Runs.First_Index .. Runs.Last_Index loop
         Require (not By_Run.Contains (Runs (Index).Id), "duplicate assessment allocation identity");
         By_Run.Insert (Runs (Index).Id, Index);
      end loop;
      for Row of Definitions loop Definition (Row); end loop;
      Sorting.Sort (Ordered_Events);
      for Row of Ordered_Events loop Event (Row); end loop;
      for Value of By_Id loop
         Require (Value.Seen and then Value.Expected = Value.Replayed, "operation history was lost or changed");
         Check_Result (Runs (Value.Run_Position), Value.Request, Value.Replayed, Children);
      end loop;
      for Run of Runs loop
         Require (not P.Has_Field (P.S (Run.Payload), "operation_head") or else Claimed_Runs.Contains (Run.Id),
                  "assessment has an orphaned operation head");
      end loop;
   exception
      when J.Invalid_Journal | O.Invalid_Request => raise Invalid_Operation with "invalid fenced operation journal";
   end Check;
end Ada_Quality.Operation_Validation;
