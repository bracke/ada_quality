with Ada_Quality.Assessment_Operations;
with Ada_Quality.Policy;
with Ada_Quality.Workspaces;
with Ada_Quality.Candidate_Sources;

--  Producer-derived dependency and complete assessment-profile identities.
package Ada_Quality.Operation_Inputs is
   --  Independent derivation of the exact source, policy, dependency and execution-profile bindings.
   function Dependencies
     (Root : String; Candidate : Candidate_Sources.View := Candidate_Sources.No_Candidate) return String;
   --  Bind the solved lock state and source identities of the staging engine's recursive local-pin closure.
   --  @param Root Canonical project root with consistent resolved Alire dependencies.
   --  @param Candidate Optional immutable overlay resolved in the registered dependency context.
   --  @return Length-framed SHA-256 identity; missing or inconsistent lock evidence raises Invalid_Request.
   function Profile (Value : Policy.Quality_Policy) return String;
   --  Bind the full assessment plan, policy limits, clean-process environment and resolved tool identities.
   --  @param Value Effective quality policy supplied to Checks.Assess.
   --  @return Length-framed SHA-256 identity of the supported full-coverage assessment profile.
   function Candidate_Profile (Value : Policy.Quality_Policy; Source : Candidate_Sources.View) return String;
   --  Extend the unchanged registered profile with the exact native producer executable and contract.
   --  @param Value Inherited effective policy.
   --  @param Source Validated immutable subject.
   --  @return Candidate assessment profile identity.
   function Snapshot_Matches
     (Request : Assessment_Operations.Assessment_Request; Value : Policy.Quality_Policy;
      Snapshot : Workspaces.Workspace) return Boolean;
   --  Verify staged bytes using the registered paths bound in the original request.
   --  @param Request Registered assessment request.
   --  @param Value Effective execution policy.
   --  @param Snapshot Private reference tree, never used as a build directory.
   --  @return True only for the exact requested inputs and execution profile.
   function Match
     (Request : Assessment_Operations.Assessment_Request; Value : Policy.Quality_Policy;
      Candidate : Candidate_Sources.View := Candidate_Sources.No_Candidate) return Boolean;
   --  Independently recompute every source, policy, toolchain, dependency and profile binding.
   --  @param Request Exact immutable request.
   --  @param Value Policy to execute.
   --  @param Candidate Exact immutable source for a candidate-scoped request.
   --  @return False when any required identity differs; unavailable evidence raises Invalid_Request.
end Ada_Quality.Operation_Inputs;
