with Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Task_Attributes;
with GNAT.SHA256;

package body Ada_Quality.Documentation_Profiles is
   type Selection is (Unbound, Original, Explicit_Leading);
   package Local is new Ada.Task_Attributes (Selection, Unbound);
   function Current return Method is (if Local.Value = Original then Default_Style else Leading);

   type Binding is record
      Baseline, Toolchain, Candidate, Digest : Unbounded_String;
      Result : Types.Indicator_Result;
   end record;
   package Coverage is new Ada.Task_Attributes (Binding, (others => <>));

   procedure Confirm_Documentation (Identity, Source, Report : String) is
      use type Types.Execution_Status, Types.Value_Kind;
      Item : Binding := Coverage.Value;
      function Field (Name : String) return String is
         Lines : constant String := ASCII.LF & Report & ASCII.LF;
         Prefix : constant String := ASCII.LF & Name & "=";
         First : constant Natural := Ada.Strings.Fixed.Index (Lines, Prefix);
         Start : constant Positive := First + Prefix'Length;
      begin
         if First = 0 or else Ada.Strings.Fixed.Index (Lines, Prefix, Start) /= 0 then return ""; end if;
         return Lines (Start .. Ada.Strings.Fixed.Index (Lines, "" & ASCII.LF, Start) - 1);
      end Field;
   begin
      if Source'Length /= 16 or else Identity'Length /= 64 or else Item.Baseline /= Source
        or else Item.Result.Execution /= Types.Succeeded or else Item.Result.Measurement.Kind /= Types.Decimal_Value
        or else Item.Candidate /= "" or else Field ("complete") /= "true"
        or else Field ("inventory") /= "gcov-production-lines-v3" or else Field ("source_fingerprint") /= Source
        or else Field ("toolchain_fingerprint") /= Item.Toolchain
      then return; end if;
      declare
         Covered : constant Natural := Natural'Value (Field ("covered"));
         Total : constant Positive := Positive'Value (Field ("total"));
      begin
         if Covered > Total or else Item.Result.Evidence /= Covered'Image & "/" & Total'Image & " lines"
           or else Item.Result.Measurement.Basis_Points /=
             Long_Long_Integer (Covered) * 10_000 / Long_Long_Integer (Total)
         then return; end if;
      end;
      Item.Candidate := To_Unbounded_String (Identity);
      Item.Digest := To_Unbounded_String (GNAT.SHA256.Digest (Report));
      Coverage.Set_Value (Item);
   exception
      when Constraint_Error => null; -- Malformed reports require measurement.
   end Confirm_Documentation;

   function Inherited (Identity, Source, Toolchain : String) return Types.Indicator_Result is
      Item : constant Binding := Coverage.Value;
   begin
      if Identity /= "" and then Item.Candidate = Identity and then Item.Baseline = Source
        and then Item.Toolchain = Toolchain and then Length (Item.Digest) = 64
      then
         return Result : Types.Indicator_Result := Item.Result do
            Append (Result.Evidence, " documentation-only-v1 " & Item.Baseline & " " & Item.Digest);
         end return;
      end if;
      return (Indicator => Types.TST_03, others => <>);
   end Inherited;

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
      for Row of Evidence.Results loop
         if Types."=" (Row.Indicator, Types.TST_03) then
            Coverage.Set_Value
              ((Baseline => Evidence.Run.Source_Id, Toolchain => Evidence.Run.Toolchain_Id,
                Result => Row, others => <>));
         end if;
      end loop;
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
