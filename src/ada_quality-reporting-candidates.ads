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

   type Comparison_Report is private;
   --  Owner-created candidate comparison, distinct from registered history and authoritative verification.

   function Compare
     (Item : Session; Baseline_Id, Candidate_Run : Positive; Native_Identity : String;
      Manifest : O.Manifest_Digest; Request : O.Request_Digest) return Comparison_Report;
   --  Compare an exact registered baseline with one exact completed candidate using the existing history engine.
   --  Policy changes are not admitted as compatible candidate evidence; there is no latest-baseline fallback.
   --  @param Item Open validated read-only reporting snapshot.
   --  @param Baseline_Id Exact completed registered-source baseline, preceding the candidate.
   --  @param Candidate_Run Exact completed candidate assessment.
   --  @param Native_Identity Expected native candidate SHA-256.
   --  @param Manifest Expected AQ manifest digest.
   --  @param Request Expected complete original assessment-request digest.
   --  @return Private comparison retaining exact selection, regressions, request and complete evidence identity.
   --  @exception Reporting_Error Missing, unfinished, substituted, reversed or differently owned evidence.

   function Conclusion (Value : Comparison_Report) return Project_Comparison;
   --  Return compatibility and regressions without inserting candidate evidence into registered history.
   --  @param Value Present owner-created comparison.
   --  @return Exact selected baseline and candidate; incompatible results never imply a passing comparison.
   --  @exception Reporting_Error Report is absent.

   function Original_Request (Value : Comparison_Report) return O.Request_Digest;
   --  Return the exact request retained by this comparison.
   --  @param Value Present owner-created comparison.
   --  @return Original immutable request SHA-256.
   --  @exception Reporting_Error Report is absent.

   function Identity (Value : Comparison_Report) return String;
   --  Bind the database, exact subjects, complete consumed evidence and comparison conclusion.
   --  @param Value Present owner-created comparison.
   --  @return Domain-separated SHA-256; hashing arbitrary caller data cannot construct a report.
   --  @exception Reporting_Error Report is absent.

private
   type Comparison_Report is record
      Present : Boolean := False;
      Verdict : Project_Comparison := (Project_Id => 1, others => <>);
      Request : O.Request_Digest;
      Digest : Ada.Strings.Unbounded.Unbounded_String;
   end record;
end Ada_Quality.Reporting.Candidates;
