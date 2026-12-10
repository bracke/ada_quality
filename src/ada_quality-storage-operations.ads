with Ada_Quality.Assessment_Operations;

--  Atomic caller-owned assessment preparation; execution belongs to the operation executor.
package Ada_Quality.Storage.Operations is
   --  Allocation and exact replay of registered-source assessment requests.
   package O renames Ada_Quality.Assessment_Operations;
   Operation_Conflict : exception;
   --  A caller identity is already bound to different immutable request contents.
   Operation_Busy : exception;
   --  Another operation call owns this handle; the caller may retry within its own bounded budget.

   type Snapshot is record
      Found : Boolean := False;
      Created : Boolean := False;
      Request : O.Assessment_Request;
      Digest : O.Request_Digest;
      Run_Id : Natural := 0;
      State : O.Operation_State := O.Prepared;
      Fence : O.Fencing_Token := 0;
   end record;
   --  Durable prepared identity; it supplies no assessment quality result.
   --  @field Found Whether the operation exists in this authoritative database.
   --  @field Created Whether this call committed the first allocation.
   --  @field Request Exact original immutable request.
   --  @field Digest Canonical request digest.
   --  @field Run_Id Stable allocated assessment identity, or zero when absent.
   --  @field State Durable operation state.
   --  @field Fence Ownership generation; a prepared operation is unowned.

   function Database_Identity (Item : in out Store) return String;
   --  Read the stable authoritative database identity without changing it.
   --  @param Item Open exclusive database handle.
   --  @return Its canonical persistent UUID.
   function Prepare (Item : in out Store; Request : O.Assessment_Request) return Snapshot;
   --  Commit the immutable request, run allocation and initial events in one transaction.
   --  @param Item Open exclusive database handle.
   --  @param Request Exact registered-source request, bound to this database and its active project.
   --  @return New or replayed allocation; different contents for the same caller identity raise Operation_Conflict.
   function Lookup (Item : in out Store; Operation : O.Operation_Id) return Snapshot;
   --  Resolve an existing caller identity without allocating a run or accepting caller-supplied result claims.
   --  @param Item Open exclusive database handle.
   --  @param Operation Present caller identity in this database's namespace.
   --  @return Exact durable snapshot, or Found=False with no run identity.
   function Is_Managed_Run (Item : in out Store; Run_Id : Positive) return Boolean;
   --  Inspect whether an assessment is controlled by an operation rather than legacy lifecycle calls.
   --  @param Item Open exclusive database handle.
   --  @param Run_Id Assessment identity.
   --  @return Whether a durable operation owns that run.
end Ada_Quality.Storage.Operations;
