with Ada.Command_Line;
with AUnit;
with AUnit.Reporter.Text;
with AUnit.Run;
with Dependency_Inventory_Suite;

procedure Dependency_Inventory_Tests is
   use type AUnit.Status;
   function Run is new AUnit.Run.Test_Runner_With_Status (Dependency_Inventory_Suite.Suite);
   Reporter : AUnit.Reporter.Text.Text_Reporter;
begin
   if Run (Reporter) = AUnit.Failure then Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure); end if;
end Dependency_Inventory_Tests;
