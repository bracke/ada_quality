with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Task_Attributes;

package body Ada_Quality.Documentation_Profiles is
   type Selection is (Unbound, Original, Explicit_Leading);
   package Local is new Ada.Task_Attributes (Selection, Unbound);
   function Current return Method is (if Local.Value = Original then Default_Style else Leading);

   procedure Bind (Snapshot : Reporting.Session; Run, Project : Positive; Source, Policy : String) is
      Evidence : constant Reporting.Assessment_Record := Reporting.Read_Assessment (Snapshot, Run);
      Selected : Selection := Unbound;
   begin
      if Evidence.Run.Candidate_Source or else Evidence.Run.Project_Id /= Project
        or else Evidence.Run.Source_Id /= Source or else Evidence.Run.Policy_Id /= Policy
        or else Local.Value /= Unbound
      then
         raise Reporting.Reporting_Error with "wrong documentation baseline";
      end if;
      for Step of Evidence.Executions loop
         if Step.Tool = "gnatdoc" then
            if Selected /= Unbound or else Ada.Strings.Fixed.Index (To_String (Step.Command), "'--warnings'") = 0 then
               raise Reporting.Reporting_Error with "ambiguous documentation baseline";
            end if;
            Selected := (if Ada.Strings.Fixed.Index (To_String (Step.Command), "'--style'") = 0
                         then Original else Explicit_Leading);
         end if;
      end loop;
      --  A project without a documentation invocation uses the current default.
      Local.Set_Value (if Selected = Unbound then Explicit_Leading else Selected);
   end Bind;
end Ada_Quality.Documentation_Profiles;
