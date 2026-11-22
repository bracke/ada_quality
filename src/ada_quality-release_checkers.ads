with Ada.Strings.Unbounded;

--  Discovers project-owned release checkers without relying on generated executables in the source tree.
package Ada_Quality.Release_Checkers is
   type Checker_Info is record
      Project_File : Ada.Strings.Unbounded.Unbounded_String;
      Executable   : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   function Discover (Root : String) return Checker_Info;
   --  Locate the conventional release-checker executable and the GPR project that declares it.
end Ada_Quality.Release_Checkers;
