with Ada_Quality.Assessment_Operations;
with Ada_Quality.Policy;
with Ada_Quality.Storage.Operations;
with Ada_Quality.Candidate_Sources;

--  Durable producer-owned execution through the existing assessment engine.
package Ada_Quality.Operation_Execution is
   --  Producer-owned execution and durable reconciliation through the existing assessment engine.
   package O renames Assessment_Operations;
   --  Shared immutable request and ownership domain.
   function Bind_Request
     (Item : in out Storage.Store; Operation : O.Operation_Id; Project : Positive;
      Value : Policy.Quality_Policy; Attempt : String) return O.Assessment_Request;
   --  Derive exact current registered-source bindings before allocating durable work.
   --  @param Item Authoritative database.
   --  @param Operation Caller-owned stable identity.
   --  @param Project Registered enabled project.
   --  @param Value Effective quality policy.
   --  @param Attempt Stable logical attempt identity.
   --  @return Complete producer-derived request; unavailable required evidence is an error.
   function Execute
     (Item : in out Storage.Store; Request : O.Assessment_Request; Worker : O.Worker_Id;
      Value : Policy.Quality_Policy) return Storage.Operations.Snapshot;
   --  Prepare, claim or reconcile the original run, maintain ownership, assess outside transactions, and publish.
   --  @param Item Authoritative database; retain the open handle until this call returns.
   --  @param Request Exact immutable registered-source request, preserved across recovery.
   --  @param Worker Present execution worker identity.
   --  @param Value Policy whose independently recomputed identity must match Request.
   --  @return Original terminal receipt on replay, or the newly persisted terminal execution outcome.

   function Bind_Candidate_Request
     (Item : in out Storage.Store; Operation : O.Operation_Id; Project : Positive;
      Source : Candidate_Sources.View; Value : Policy.Quality_Policy; Attempt : String)
      return O.Assessment_Request;
   --  Bind immutable native source to the registered project and its inherited effective policy.
   --  @param Item Authoritative database.
   --  @param Operation Stable caller identity.
   --  @param Project Enabled registered project identity.
   --  @param Source Validated native source in that exact registered context.
   --  @param Value Trusted effective policy; never loaded from candidate files.
   --  @param Attempt Stable logical attempt identity.
   --  @return Producer-derived candidate request with all source and native producer bindings.

   function Execute_Candidate
     (Item : in out Storage.Store; Request : O.Assessment_Request; Worker : O.Worker_Id;
      Source : Candidate_Sources.View; Value : Policy.Quality_Policy) return Storage.Operations.Snapshot;
   --  Assess a candidate through the existing fenced execution, heartbeat, recovery and publication path.
   --  @param Item Authoritative database.
   --  @param Request Exact immutable candidate request, preserved across recovery.
   --  @param Worker Present execution worker.
   --  @param Source Exact producer-resolved candidate subject.
   --  @param Value Inherited policy whose independently recomputed identity must match Request.
   --  @return Original candidate-scoped terminal receipt on replay or newly persisted execution outcome.
end Ada_Quality.Operation_Execution;
