with Ada_Quality.Assessment_Operations;

--  Explicit candidate reporting; these subjects never participate in registered project history or selection.
package Ada_Quality.Reporting.Candidates is
   --  Read-only candidate evidence with its complete immutable operation binding.
   package O renames Ada_Quality.Assessment_Operations;
   --  Authoritative identity and request types.

   type Assessment_Record is record
      Request  : O.Assessment_Request;
      Digest   : O.Request_Digest;
      Evidence : Ada_Quality.Reporting.Assessment_Record;
   end record;
   --  Completed candidate evidence and the exact request validated in the same database snapshot.
   --  @field Request All original native, manifest, database, project, policy and execution bindings.
   --  @field Digest Canonical SHA-256 identity of Request.
   --  @field Evidence Completed measurement results, retaining Candidate_Source=True.

   function Runs (Item : Session; Project_Id : Natural := 0) return Run_Vectors.Vector;
   --  Enumerate candidate allocations separately, in ascending identity order.
   --  @param Item Open validated reporting snapshot.
   --  @param Project_Id Registered owner filter; zero selects all owners.
   --  @return Candidate run metadata in every lifecycle state.

   function Read
     (Item : Session; Run_Id : Positive; Native_Identity : String; Manifest : O.Manifest_Digest)
      return Assessment_Record;
   --  Read a completed candidate only when both caller-supplied subject bindings match exactly.
   --  @param Item Open validated reporting snapshot.
   --  @param Run_Id Candidate assessment identity.
   --  @param Native_Identity Expected native candidate SHA-256, without normalization.
   --  @param Manifest Expected present AQ manifest digest.
   --  @return Complete request and its measurement evidence from the same immutable snapshot.
   --  @exception Reporting_Error Closed snapshot, unknown/noncandidate run, unfinished run or mismatched binding.
end Ada_Quality.Reporting.Candidates;
