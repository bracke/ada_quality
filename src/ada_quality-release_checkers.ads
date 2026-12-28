with Ada.Strings.Unbounded;

--  Discovers project-owned release checkers without relying on generated executables in the source tree.
package Ada_Quality.Release_Checkers is
   type Checker_Info is record
      Project_File : Ada.Strings.Unbounded.Unbounded_String;
      Executable   : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   function Complete_Acceptance (Plan, Output : String) return Boolean;
   --  Require exactly the ordered acceptance receipts declared by the checker.
   --  @param Plan Complete versioned plan from the isolated owner.
   --  @param Output Complete output of the corresponding assessment.
   --  @return False for missing, repeated, malformed or differently scoped receipts.

   function Discover (Root : String) return Checker_Info;
   --  Locate the conventional release-checker executable and the GPR project that declares it.
end Ada_Quality.Release_Checkers;
