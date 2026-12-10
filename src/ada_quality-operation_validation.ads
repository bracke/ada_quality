with Ada_Quality.Operation_Journal;
with Ada_Quality.Persistence;

--  Cross-table validation of immutable requests, append-only ownership history and terminal evidence.
private package Ada_Quality.Operation_Validation is
   --  Independent validation of allocation bindings, complete ownership history and exact terminal evidence.
   package P renames Ada_Quality.Persistence;
   --  Canonical persistent row envelope.
   package J renames Ada_Quality.Operation_Journal;
   --  Canonical event and terminal-evidence digests.
   type Child_Tables is array (P.Indicator_Results_Table .. P.Events_Table) of P.Entity_Vectors.Vector;
   --  Complete assessment result, measurement, finding, execution and legacy event inventory.
   Invalid_Operation : exception;
   --  The immutable request, ownership journal or assessment evidence is inconsistent.

   function Outcome_For
     (Run : P.Entity; Children : Child_Tables; Head : J.Head) return J.Evidence_Digest;
   --  Hash canonical persisted evidence without the redundant head, in deterministic table/row order.
   --  @param Run Exact terminal assessment row, optionally containing its redundant head.
   --  @param Children Persisted assessment evidence inventory.
   --  @param Head Immutable operation/request/run binding.
   --  @return Distinct evidence digest bound to the exact request and selected assessment rows.
   procedure Check
     (Definitions, Events, Runs : P.Entity_Vectors.Vector; Children : Child_Tables; Database_Identity : String);
   --  Reject missing heads, broken chains, stale fences, wrong allocations and changed terminal evidence.
   --  @param Definitions Complete immutable operation inventory.
   --  @param Events Complete append-only operation journal.
   --  @param Runs Complete assessment allocation inventory, including unmanaged historical runs.
   --  @param Children Complete assessment evidence inventory.
   --  @param Database_Identity Authoritative database UUID from validated schema metadata.
end Ada_Quality.Operation_Validation;
