with Ada_Quality.Assessment_Operations;

--  Atomic caller-owned assessment preparation; execution belongs to the operation executor.
package Ada_Quality.Storage.Operations is
   --  Allocation and exact replay of registered-source assessment requests.
   package O renames Ada_Quality.Assessment_Operations;
   Operation_Conflict : exception;
   --  A caller identity is already bound to different immutable request contents.
   Operation_Busy : exception;
   --  Another operation call owns this handle; the caller may retry within its own bounded budget.
   Lease_Lost : exception;
   --  The presented worker or fence no longer owns a live lease.
   subtype Lease_Seconds is Positive range 1 .. 3_600;
   --  Bounded ownership duration measured by the producer's UTC clock.

   type Snapshot is record
      Found : Boolean := False;
      Created : Boolean := False;
      Request : O.Assessment_Request;
      Digest : O.Request_Digest;
      Run_Id : Natural := 0;
      State : O.Operation_State := O.Prepared;
      Fence : O.Fencing_Token := 0;
      Worker : O.Worker_Id;
      Lease_Expires_At : O.Lease_Instant := 0;
   end record;
   --  Durable prepared identity; it supplies no assessment quality result.
   --  @field Found Whether the operation exists in this authoritative database.
   --  @field Created Whether this call committed the first allocation.
   --  @field Request Exact original immutable request.
   --  @field Digest Canonical request digest.
   --  @field Run_Id Stable allocated assessment identity, or zero when absent.
   --  @field State Durable operation state.
   --  @field Fence Ownership generation; a prepared operation is unowned.
   --  @field Worker Current lease holder, absent for unowned and terminal states.
   --  @field Lease_Expires_At Authoritative UTC millisecond deadline, zero when unowned.

   function Database_Identity (Item : in out Store) return String;
   --  Read the stable authoritative database identity without changing it.
   --  @param Item Open exclusive database handle.
   --  @return Its canonical persistent UUID.
   function Prepare (Item : in out Store; Request : O.Assessment_Request) return Snapshot;
   --  Commit the immutable request, run allocation and initial events in one transaction.
   --  @param Item Open exclusive database handle.
   --  @param Request Exact registered-source request, bound to this database and its active project.
   --  @return New or replayed allocation; different contents for the same caller identity raise Operation_Conflict.
   function Prepare_Candidate (Item : in out Store; Request : O.Assessment_Request) return Snapshot;
   --  Allocate an explicitly candidate-scoped request without promoting it to registered evidence.
   --  @param Item Authoritative database.
   --  @param Request Complete immutable candidate request derived by the candidate executor.
   --  @return Original or new candidate allocation, retaining the exact native subject and manifest bindings.
   procedure Without_Writer (Item : in out Store; Work : not null access procedure);
   --  Run external assessment work outside the file lock. During the callback,
   --  Lookup and Renew use short, independently fenced database sessions.

   function Lookup (Item : in out Store; Operation : O.Operation_Id) return Snapshot;
   --  Resolve an existing caller identity without allocating a run or accepting caller-supplied result claims.
   --  @param Item Open exclusive database handle.
   --  @param Operation Present caller identity in this database's namespace.
   --  @return Exact durable snapshot, or Found=False with no run identity.
   function Claim
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id;
      Seconds : Lease_Seconds := 60) return Snapshot;
   --  Acquire prepared or interrupted work, fencing any expired holder before recovery.
   --  @param Item Authoritative open database.
   --  @param Operation Existing caller identity.
   --  @param Worker Present worker requesting exclusive ownership.
   --  @param Seconds Bounded duration of the new lease.
   --  @return Claimed snapshot, or the immutable terminal snapshot on replay.
   function Renew
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id;
      Fence : O.Fencing_Token; Seconds : Lease_Seconds := 60) return Snapshot;
   --  Extend a live lease without advancing its fencing generation.
   --  @param Item Authoritative open database.
   --  @param Operation Existing caller identity.
   --  @param Worker Current lease holder.
   --  @param Fence Exact current ownership generation.
   --  @param Seconds Bounded duration measured from the producer's current clock sample.
   --  @return Renewed snapshot; an already later live deadline is retained.
   function Resume
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id;
      Fence : O.Fencing_Token) return Snapshot;
   --  Admit re-execution after the current recovery owner has reconciled persisted evidence.
   --  @param Item Authoritative open database.
   --  @param Operation Existing caller identity.
   --  @param Worker Current recovery owner.
   --  @param Fence Exact current ownership generation.
   --  @return Running snapshot with the same lease and fence.
   function Interrupt
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id;
      Fence : O.Fencing_Token; Reason : String) return Snapshot;
   --  Relinquish live ownership while retaining the same operation and run for recovery.
   --  @param Item Authoritative open database.
   --  @param Operation Existing caller identity.
   --  @param Worker Current lease holder.
   --  @param Fence Exact current ownership generation.
   --  @param Reason Nonempty bounded printable explanation retained in append-only history.
   --  @return Unowned interrupted snapshot retaining its fencing generation.
   function Cancel
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id;
      Fence : O.Fencing_Token; Reason : String) return Snapshot;
   --  Atomically retain an interrupted run and terminal cancellation evidence.
   --  @param Item Authoritative open database.
   --  @param Operation Existing caller identity.
   --  @param Worker Current lease holder, or explicit cancellation worker for unowned work.
   --  @param Fence Exact retained generation; zero is accepted only for prepared cancellation.
   --  @param Reason Nonempty bounded printable cancellation explanation.
   --  @return Immutable terminal cancelled snapshot.
   function Fail
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id;
      Fence : O.Fencing_Token; Reason : String) return Snapshot;
   --  Atomically retain an interrupted run and terminal execution-failure evidence.
   --  @param Item Authoritative open database.
   --  @param Operation Existing caller identity.
   --  @param Worker Current lease holder.
   --  @param Fence Exact current ownership generation.
   --  @param Reason Nonempty bounded printable failure explanation.
   --  @return Immutable terminal failed snapshot.
   function Publish
     (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id;
      Fence : O.Fencing_Token; Value : Types.Assessment) return Snapshot;
   --  Commit exact bound assessment evidence and terminal operation state under a live fence.
   --  @param Item Authoritative open database.
   --  @param Operation Existing caller identity.
   --  @param Worker Current lease holder.
   --  @param Fence Exact current ownership generation.
   --  @param Value Complete assessment with exact run, project, path, source, policy and toolchain bindings.
   --  @return Immutable terminal snapshot bound to the exact persisted evidence.
   function Is_Managed_Run (Item : in out Store; Run_Id : Positive) return Boolean;
   --  Inspect whether an assessment is controlled by an operation rather than legacy lifecycle calls.
   --  @param Item Open exclusive database handle.
   --  @param Run_Id Assessment identity.
   --  @return Whether a durable operation owns that run.
end Ada_Quality.Storage.Operations;
