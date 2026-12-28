with Ada.Characters.Handling;
with Ada.Directories;
with Ada.Strings.Fixed;
with Project_Tools.Ada_Source.Tokens;
with Project_Tools.Files;
with Ada_Quality.Bounded_Files;
with Ada_Quality.Project_Inventory;
with Ada_Quality.Resource_Limits;

package body Ada_Quality.Release_Checkers is
   use Ada.Strings.Unbounded;

   function Complete_Acceptance (Plan, Output : String) return Boolean is
      Header : constant String := "gate-plan-v1 acceptance ";
      Marker : constant String := "gate-receipt-v1 ";
      Prefix : constant String := Marker & "acceptance ";
      Declared : constant String := Ada.Strings.Fixed.Trim (Plan, Ada.Strings.Both);
      Actual : Unbounded_String;
      Start : Positive := Output'First;

      function Consume (Line : String) return Boolean is
         Last : constant Integer := Line'Last - 65;
      begin
         if Line'Length < Marker'Length or else Line (Line'First .. Line'First + Marker'Length - 1) /= Marker then
            return True;
         elsif Last < Line'First + Prefix'Length or else Line (Line'First .. Line'First + Prefix'Length - 1) /= Prefix
           or else Line (Last + 1) /= ' '
           or else (for some J in Last + 2 .. Line'Last => Line (J) not in '0' .. '9' | 'a' .. 'f')
         then
            return False;
         end if;
         declare
            Name : constant String := Line (Line'First + Prefix'Length .. Last);
         begin
            if (for some C of Name => C not in 'a' .. 'z' | '0' .. '9' | '-')
              or else Ada.Strings.Fixed.Index (" " & To_String (Actual) & " ", " " & Name & " ") /= 0
            then
               return False;
            end if;
            if Length (Actual) > 0 then Append (Actual, " "); end if;
            Append (Actual, Name);
            return Length (Actual) <= Declared'Length;
         end;
      end Consume;
   begin
      for J in Output'Range loop
         if Output (J) = ASCII.LF then
            if not Consume (Output (Start .. J - 1)) then return False; end if;
            Start := J + 1;
         end if;
      end loop;
      if Start <= Output'Last and then not Consume (Output (Start .. Output'Last)) then return False; end if;
      return Length (Actual) > 0 and then
        (Declared = Header & To_String (Actual) or else Declared = Header & To_String (Actual) & ASCII.LF);
   end Complete_Acceptance;

   function Checker_Project (Directory : String) return String is
      Projects : constant Project_Tools.Files.Path_List :=
        Project_Tools.Files.List_Tree
          (Directory, "*.gpr", Ada_Quality.Project_Inventory.Excluded_Source_Directories);
      Canonical : constant String := Ada.Directories.Full_Name (Directory);
   begin
      for Project_File of Projects loop
         if Ada.Directories.Containing_Directory (To_String (Project_File)) = Canonical then
            declare
               Data : constant String := Ada_Quality.Bounded_Files.Read
                 (To_String (Project_File), Ada_Quality.Resource_Limits.Maximum_File_Bytes);
               Code : constant String := Ada.Characters.Handling.To_Lower
                 (Project_Tools.Ada_Source.Tokens.Without_Comments (Data));
            begin
               --  A proof project may mention tests/bin/check_all in a comment.
               if Ada.Strings.Fixed.Index (Code, """check_all.adb""") > 0 or else
                 Ada.Strings.Fixed.Index (Code, """check_all""") > 0
               then
                  return To_String (Project_File);
               end if;
            end;
         end if;
      end loop;
      return "";
   exception
      when Ada.Directories.Name_Error | Ada.Directories.Use_Error | Constraint_Error =>
         return "";
   end Checker_Project;

   function Discover (Root : String) return Checker_Info is
      function Discover_In (Directory, Executable : String) return Checker_Info is
         Project_File : constant String := Checker_Project (Directory);
      begin
         if Project_File'Length > 0 or else Project_Tools.Files.File_Exists (Executable) then
            return
              (Project_File => To_Unbounded_String (Project_File),
               Executable => To_Unbounded_String (Executable));
         end if;
         return (others => Null_Unbounded_String);
      end Discover_In;

      Result : Checker_Info := Discover_In
        (Project_Tools.Files.Join (Root, "tools"), Project_Tools.Files.Join (Root, "tools/bin/check_all"));
   begin
      if Length (Result.Executable) = 0 then
         Result := Discover_In (Root, Project_Tools.Files.Join (Root, "bin/check_all"));
      end if;
      if Length (Result.Executable) = 0 then
         Result := Discover_In
           (Project_Tools.Files.Join (Root, "tests"),
            Project_Tools.Files.Join (Root, "tests/bin/check_all"));
      end if;
      return Result;
   end Discover;
end Ada_Quality.Release_Checkers;
