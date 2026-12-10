with Ada.Command_Line;
with AUnit;
with AUnit.Reporter.Text;
with AUnit.Run;
with AUnit.Options;
with AUnit.Test_Filters;
with Ada_Quality_All_Tests;

procedure Ada_Quality_Tests is
   use type AUnit.Status;
   function Execute is new AUnit.Run.Test_Runner_With_Status (Ada_Quality_All_Tests.Suite);
   Reporter : AUnit.Reporter.Text.Text_Reporter;
   Options : AUnit.Options.AUnit_Options;
   Filter : aliased AUnit.Test_Filters.Name_Filter;
begin
   if Ada.Command_Line.Argument_Count = 1 then
      AUnit.Test_Filters.Set_Name (Filter, Ada.Command_Line.Argument (1));
      Options.Filter := Filter'Unchecked_Access;
   elsif Ada.Command_Line.Argument_Count /= 0 then
      raise Constraint_Error with "expected zero arguments for the full suite, or one test-name prefix";
   end if;
   if Execute (Reporter, Options) = AUnit.Failure then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Ada_Quality_Tests;
