with Ada_Quality.Assessment_Operations;
with Ada_Quality.Policy;

--  Producer-derived dependency and complete assessment-profile identities.
package Ada_Quality.Operation_Inputs is
   --  Independent derivation of the exact source, policy, dependency and execution-profile bindings.
   function Dependencies (Root : String) return String;
   --  Bind the solved lock state and source identities of the staging engine's recursive local-pin closure.
   --  @param Root Canonical project root with consistent resolved Alire dependencies.
   --  @return Length-framed SHA-256 identity; missing or inconsistent lock evidence raises Invalid_Request.
   function Profile (Value : Policy.Quality_Policy) return String;
   --  Bind the full assessment plan, policy limits, clean-process environment and resolved tool identities.
   --  @param Value Effective quality policy supplied to Checks.Assess.
   --  @return Length-framed SHA-256 identity of the supported full-coverage assessment profile.
   function Match
     (Request : Assessment_Operations.Assessment_Request; Value : Policy.Quality_Policy) return Boolean;
   --  Independently recompute every source, policy, toolchain, dependency and profile binding.
   --  @param Request Exact immutable request.
   --  @param Value Policy to execute.
   --  @return False when any required identity differs; unavailable evidence raises Invalid_Request.
end Ada_Quality.Operation_Inputs;
