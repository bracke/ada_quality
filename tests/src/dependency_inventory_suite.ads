with AUnit.Test_Suites;

package Dependency_Inventory_Suite is
   function Suite return AUnit.Test_Suites.Access_Test_Suite;
   --  @return Source identity and resolution regression cases.
end Dependency_Inventory_Suite;
