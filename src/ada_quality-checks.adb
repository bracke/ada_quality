with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Calendar;
with Ada.Calendar.Formatting;
with Ada.Characters.Handling;
with Ada.Characters.Latin_1;
with Ada.Containers.Ordered_Sets;
with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Interfaces;
with Project_Tools.Gcov;
with Project_Tools.Links;
with Project_Tools.Processes;
with Project_Tools.Ada_Source;
with Project_Tools.Ada_Source.Tokens;
with Project_Tools.Release_Checks;
with Project_Tools.TOML;
with Regexp;
with Ada_Quality.Evaluation;
with Ada_Quality.Bounded_Files;
with Ada_Quality.Finding_Identity;
with Ada_Quality.Manifests;
with Ada_Quality.Project_Inventory;
with Ada_Quality.Resource_Limits;
with Ada_Quality.Source_Safety;
with Ada_Quality.Tools;


--  AQ-WAIVER: SRC-03 target=find_review_waiver owner=aq expires=2027-11-21 justification=structured-waiver-parser
package body Ada_Quality.Checks is
   use Ada.Strings.Unbounded;
   use Ada_Quality.Types;
   use type Interfaces.Unsigned_64;
   use type Ada.Containers.Count_Type;
   use type Ada.Directories.File_Kind;
   use type Ada.Directories.File_Size;
   use type Ada_Quality.Execution.Run_Status;
   use type Regexp.Compile_Status;
   use type Regexp.Match_Status;
   use type Project_Tools.TOML.String_Parse_Status;

   Secret_Pattern : constant Regexp.Compile_Result :=
     --  A credential is embedded only when a string literal is assigned; the scanned line keeps the opening quote
     --  of each literal, so Password := Field_Is_Masked or Token := Read_Token are not reported.
     Regexp.Compile
       ("(aws_secret_access_key|password|api_key|access_token)\s*(:\s*constant\s+string\s*)?:=\s*""");
   Local_Pin_Pattern : constant Regexp.Compile_Result :=
     Regexp.Compile ("path\s*=");

   package Text_Vectors is new Ada.Containers.Vectors
     (Index_Type => Positive, Element_Type => Ada.Strings.Unbounded.Unbounded_String);
   package Text_Sorting is new Text_Vectors.Generic_Sorting
     ("<" => Ada.Strings.Unbounded."<");
   package Text_Sets is new Ada.Containers.Ordered_Sets
     (Element_Type => Ada.Strings.Unbounded.Unbounded_String,
      "<" => Ada.Strings.Unbounded."<",
      "=" => Ada.Strings.Unbounded."=");

   type Dependency_Entry is record
      Name       : Ada.Strings.Unbounded.Unbounded_String;
      Constraint : Ada.Strings.Unbounded.Unbounded_String;
   end record;
   package Dependency_Vectors is new Ada.Containers.Vectors
     (Index_Type => Positive, Element_Type => Dependency_Entry);

   Maximum_Tree_Depth : constant Positive :=
     Ada_Quality.Resource_Limits.Maximum_Tree_Depth;
   Maximum_Project_Files : constant Positive :=
     Ada_Quality.Resource_Limits.Maximum_Project_Files;
   Maximum_File_Bytes : constant Positive :=
     Ada_Quality.Resource_Limits.Maximum_File_Bytes;
   Maximum_Analysis_Bytes : constant Positive :=
     Ada_Quality.Resource_Limits.Maximum_Aggregate_Bytes;

   function Contains (Text, Pattern : String) return Boolean is
     (Ada.Strings.Fixed.Index (Text, Pattern) > 0);

   function Lower (Text : String) return String is
     (Ada.Characters.Handling.To_Lower (Text));

   function Starts_With (Text, Prefix : String) return Boolean is
     (Text'Length >= Prefix'Length and then
      Text (Text'First .. Text'First + Prefix'Length - 1) = Prefix);

   function Normalize_Test_Output (Text : String) return String is
      Result : Ada.Strings.Unbounded.Unbounded_String;
      Start  : Positive := Text'First;

      procedure Append_Line (Line : String) is
         Normalized : constant String := Lower (Ada.Strings.Fixed.Trim (Line, Ada.Strings.Both));
         Volatile   : constant Boolean :=
           Starts_With (Normalized, "elapsed:") or else Starts_With (Normalized, "elapsed time:") or else
           Starts_With (Normalized, "duration:") or else Starts_With (Normalized, "timestamp:") or else
           Starts_With (Normalized, "time:");
      begin
         if not Volatile then Append (Result, Line & Ada.Characters.Latin_1.LF); end if;
      end Append_Line;
   begin
      if Text'Length = 0 then return ""; end if;
      for J in Text'Range loop
         if Text (J) = Ada.Characters.Latin_1.LF then
            Append_Line ((if J = Start then "" else Text (Start .. J - 1)));
            Start := J + 1;
         end if;
      end loop;
      if Start <= Text'Last then Append_Line (Text (Start .. Text'Last)); end if;
      return To_String (Result);
   end Normalize_Test_Output;

   function Matches (Pattern : Regexp.Compile_Result; Text : String) return Boolean is
     (Pattern.Status = Regexp.Compile_Ok and then
      Regexp.Find_First (Pattern.Expression, Text).Status = Regexp.Match_Ok);

   function Owned_Diagnostic (Line, Owned : String) return Boolean is
      Colon : constant Natural := Ada.Strings.Fixed.Index (Line, ":");
      File  : constant String := (if Colon > Line'First then Line (Line'First .. Colon - 1) else "");
      Slash : constant Natural := Ada.Strings.Fixed.Index (File, "/", Ada.Strings.Backward);
      Name  : constant String := (if Slash > 0 then File (Slash + 1 .. File'Last) else File);
   begin
      --  A diagnostic without a source file is about the generation itself and always belongs to the project.
      if Owned'Length = 0 or else Name'Length < 5 or else
        Name (Name'Last - 3 .. Name'Last) not in ".ads" | ".adb"
      then
         return True;
      end if;
      return Ada.Strings.Fixed.Index (Owned, ASCII.LF & Name & ASCII.LF) > 0;
   end Owned_Diagnostic;

   function Documentation_Warning_Count (Output : String; Owned : String := "") return Natural is
      Text    : constant String := Lower (Output);
      Pattern : constant String := " is not documented";
      Start   : Natural := Text'First;
      Warnings : Text_Sets.Set;

      procedure Include_Line (Last : Natural) is
      begin
         if Last >= Start and then Ada.Strings.Fixed.Index (Text (Start .. Last), Pattern) > 0 and then
           Owned_Diagnostic (Text (Start .. Last), Owned)
         then
            Warnings.Include (To_Unbounded_String (Text (Start .. Last)));
         end if;
      end Include_Line;
   begin
      if Text'Length = 0 then return 0; end if;
      for Index in Text'Range loop
         if Text (Index) = Ada.Characters.Latin_1.LF then
            Include_Line (Index - 1);
            Start := Index + 1;
         end if;
      end loop;
      if Start <= Text'Last then Include_Line (Text'Last); end if;
      return Natural (Warnings.Length);
   end Documentation_Warning_Count;

   function Has_Documentation_Warning (Output : String; Owned : String := "") return Boolean is
      Text  : constant String := Lower (Output);
      Start : Natural := Text'First;
   begin
      for Index in Text'Range loop
         if Text (Index) = Ada.Characters.Latin_1.LF or else Index = Text'Last then
            declare
               Last : constant Natural := (if Text (Index) = Ada.Characters.Latin_1.LF then Index - 1 else Index);
            begin
               if Last >= Start and then Ada.Strings.Fixed.Index (Text (Start .. Last), "warning:") > 0 and then
                 Owned_Diagnostic (Text (Start .. Last), Owned)
               then
                  return True;
               end if;
            end;
            Start := Index + 1;
         end if;
      end loop;
      return False;
   end Has_Documentation_Warning;

   function Valid_Manifest (Text : String) return Boolean is
      Name, Version : Ada.Strings.Unbounded.Unbounded_String;
   begin
      return Ada_Quality.Manifests.Top_Level_String (Text, "name", Name) and then
        Ada_Quality.Manifests.Top_Level_String (Text, "version", Version);
   end Valid_Manifest;

   function Has_Manifest_String (Text, Key : String) return Boolean is
      Value : Ada.Strings.Unbounded.Unbounded_String;
   begin
      return Ada_Quality.Manifests.Top_Level_String (Text, Key, Value);
   end Has_Manifest_String;

   function Without_TOML_Comments (Text : String) return String is
      Result    : String := Text;
      In_String : Boolean := False;
      Quote     : Character := Character'Val (0);
      Escaped   : Boolean := False;
   begin
      for J in Text'Range loop
         if Text (J) = Ada.Characters.Latin_1.LF then
            In_String := False;
            Escaped := False;
         elsif not In_String and then Text (J) = '#' then
            declare
               K : Natural := J;
            begin
               while K <= Text'Last and then Text (K) /= Ada.Characters.Latin_1.LF loop
                  Result (K) := ' ';
                  K := K + 1;
               end loop;
            end;
         elsif In_String then
            if Text (J) = Quote and then not Escaped then In_String := False; end if;
            Escaped := Text (J) = '\' and then not Escaped;
         elsif Text (J) in ''' | '"' then
            In_String := True;
            Quote := Text (J);
         end if;
      end loop;
      return Result;
   end Without_TOML_Comments;

   function TOML_Structure (Text : String) return String is
      Result    : String := Without_TOML_Comments (Text);
      In_String : Boolean := False;
      Quote     : Character := Character'Val (0);
      Escaped   : Boolean := False;
   begin
      for J in Result'Range loop
         if Result (J) = Ada.Characters.Latin_1.LF then
            In_String := False;
            Escaped := False;
         elsif In_String then
            declare
               Current : constant Character := Result (J);
            begin
               Result (J) := ' ';
               if Current = Quote and then not Escaped then In_String := False; end if;
               Escaped := Current = '\' and then not Escaped;
            end;
         elsif Result (J) in ''' | '"' then
            In_String := True;
            Quote := Result (J);
            Result (J) := ' ';
         end if;
      end loop;
      return Result;
   end TOML_Structure;

   function Has_Suffix (Text, Suffix : String) return Boolean;

   --  Return the string elements of the top-level array Key in an Alire manifest, or an empty vector when Key is
   --  absent or its array is malformed.
   function Manifest_Strings (Text, Key : String) return Text_Vectors.Vector is
      Result : Text_Vectors.Vector;
      Values : Ada_Quality.Manifests.String_Vectors.Vector;
   begin
      if Ada_Quality.Manifests.Top_Level_String_Array (Text, Key, Values) then
         for Value of Values loop Result.Append (Value); end loop;
      end if;
      return Result;
   end Manifest_Strings;

   function Dependency_Consistency
     (Manifest_Text, Lock_Text : String) return Dependency_Evidence_Status is separate;

   procedure Parse_SPDX
     (Text : String;
      Valid, Supported : out Boolean;
      Licenses, Exceptions : out Text_Vectors.Vector) is separate;

   function License_Evidence
     (Root, Manifest_Text : String) return Metadata_Evidence_Status is separate;

   function Valid_Release_Manifest (Manifest_Text : String) return Boolean is
     (Valid_Manifest (Manifest_Text) and then
      Has_Manifest_String (Manifest_Text, "licenses") and then
      Has_Manifest_String (Manifest_Text, "description") and then
      not Manifest_Strings (Manifest_Text, "authors").Is_Empty and then
      not Manifest_Strings (Manifest_Text, "maintainers").Is_Empty);

   function Classify_Proof_Applicability
     (SPARK_Declared, Project_Available : Boolean) return Proof_Applicability_Status is
     (if not SPARK_Declared then Proof_Not_Applicable
      elsif Project_Available then Proof_Ready else Proof_Blocked);

   function Named_Project_File
     (Root, Name : String; Files : Project_Tools.Files.Path_List) return String
   is
      Preferred : constant String := Project_Tools.Files.Join (Root, Name);
      Nested    : Ada.Strings.Unbounded.Unbounded_String;
   begin
      for Item of Files loop
         if To_String (Item) = Preferred then
            return Preferred;
         elsif Length (Nested) = 0 and then Ada.Directories.Simple_Name (To_String (Item)) = Name then
            Nested := Item;
         end if;
      end loop;
      return To_String (Nested);
   end Named_Project_File;

   function Manifest_Project_Files (Root, Text : String) return Text_Vectors.Vector is
      Result : Text_Vectors.Vector;
   begin
      for Item of Manifest_Strings (Text, "project-files") loop
         declare
            Relative_Path : constant String := To_String (Item);
            Full_Path     : constant String := Project_Tools.Files.Join (Root, Relative_Path);
         begin
            if Relative_Path'Length > 0 and then Has_Suffix (Lower (Relative_Path), ".gpr") and then
              Project_Tools.Files.File_Exists (Full_Path)
            then
               Result.Append (To_Unbounded_String (Full_Path));
            end if;
         end;
      end loop;
      return Result;
   end Manifest_Project_Files;

   function Test_Manifest_Text (Root : String) return String is
      Manifest : constant String := Project_Tools.Files.Join (Root, "tests/alire.toml");
   begin
      return
        (if Project_Tools.Files.File_Exists (Manifest)
         then Ada_Quality.Bounded_Files.Read (Manifest, Maximum_File_Bytes) else "");
   end Test_Manifest_Text;

   function Test_Project_File (Root : String) return String is
      Text  : constant String := Test_Manifest_Text (Root);
      Tests : constant String := Project_Tools.Files.Join (Root, "tests");
   begin
      if Text'Length = 0 then
         return "";
      end if;
      declare
         Listed : constant Text_Vectors.Vector := Manifest_Project_Files (Tests, Text);
      begin
         return
           (if not Listed.Is_Empty then To_String (Listed.First_Element)
            else Project_Tools.Files.Join (Tests, Project_Tools.TOML.String_Value_After (Text, "name", Text'First)
                                                  & ".gpr"));
      end;
   end Test_Project_File;

   function Test_Suite_Executable (Root : String) return String is
      Text : constant String := Test_Manifest_Text (Root);
   begin
      if Text'Length = 0 then
         return "";
      end if;
      declare
         Listed : constant Text_Vectors.Vector := Manifest_Strings (Text, "executables");
      begin
         return Project_Tools.Files.Join
           (Root, "tests/bin/" & (if not Listed.Is_Empty then To_String (Listed.First_Element)
                                  else Project_Tools.TOML.String_Value_After (Text, "name", Text'First)));
      end;
   end Test_Suite_Executable;

   function Dedicated_Proof_Projects (Root : String) return Project_Tools.Files.Path_List is
      Names  : Text_Vectors.Vector;
      Search : Ada.Directories.Search_Type;
      Item   : Ada.Directories.Directory_Entry_Type;
   begin
      if Ada.Directories.Exists (Root) then
         Ada.Directories.Start_Search
           (Search, Root, "*.gpr", [Ada.Directories.Ordinary_File => True, others => False]);
         while Ada.Directories.More_Entries (Search) loop
            Ada.Directories.Get_Next_Entry (Search, Item);
            declare
               Name : constant String := Ada.Directories.Simple_Name (Item);
               Suffix : constant String := "_spark.gpr";
            begin
               if Ada.Strings.Fixed.Index (Name, "spark") = Name'First
                 or else (Name'Length > Suffix'Length and then
                          Name (Name'Last - Suffix'Length + 1 .. Name'Last) = Suffix)
               then
                  Names.Append (To_Unbounded_String (Ada.Directories.Full_Name (Item)));
               end if;
            end;
         end loop;
         Ada.Directories.End_Search (Search);
         Text_Sorting.Sort (Names);
      end if;
      return Result : Project_Tools.Files.Path_List (1 .. Natural (Names.Length)) do
         for Index in Result'Range loop
            Result (Index) := Names (Index);
         end loop;
      end return;
   end Dedicated_Proof_Projects;

   function Is_Skipped (Name : String) return Boolean is
     (Ada_Quality.Project_Inventory.Is_Excluded_Source_Directory (Name));

   function Has_Suffix (Text, Suffix : String) return Boolean is
     (Text'Length >= Suffix'Length and then
      Text (Text'Last - Suffix'Length + 1 .. Text'Last) = Suffix);

   function Code_Without_Comments_And_Strings (Path : String) return String is
      Data       : constant String := Ada_Quality.Bounded_Files.Read (Path, Maximum_File_Bytes);
      Normalized : String := Data;
      In_String  : Boolean := False;
      In_Comment : Boolean := False;
      J          : Natural := Data'First;
   begin
      while J <= Data'Last loop
         if In_Comment then
            if Data (J) = Ada.Characters.Latin_1.LF then In_Comment := False; end if;
            Normalized (J) := ' ';
            J := J + 1;
         elsif not In_String and then J < Data'Last and then Data (J .. J + 1) = "--" then
            Normalized (J .. J + 1) := "  ";
            In_Comment := True;
            J := J + 2;
         elsif Data (J) = '"' then
            Normalized (J) := ' ';
            if In_String and then J < Data'Last and then Data (J + 1) = '"' then
               Normalized (J + 1) := ' ';
               J := J + 2;
            else
               In_String := not In_String;
               J := J + 1;
            end if;
         else
            if In_String then Normalized (J) := ' '; end if;
            J := J + 1;
         end if;
      end loop;
      return Lower (Normalized);
   end Code_Without_Comments_And_Strings;

   function Ada_Code_Has_Token (Path, Token : String) return Boolean is
      Code  : constant String := Code_Without_Comments_And_Strings (Path);
      Match : Natural := Code'First;

      function Identifier_Character (Value : Character) return Boolean is
        (Value in 'a' .. 'z' | '0' .. '9' or else Value = '_');
   begin
      loop
         Match := Ada.Strings.Fixed.Index (Code, Lower (Token), From => Match);
         if Match = 0 then return False; end if;
         declare
            Last : constant Natural := Match + Token'Length - 1;
         begin
            if (Match = Code'First or else not Identifier_Character (Code (Match - 1))) and then
              (Last = Code'Last or else not Identifier_Character (Code (Last + 1)))
            then
               return True;
            end if;
            Match := Last + 1;
         end;
      end loop;
   end Ada_Code_Has_Token;

   function Relative (Root, Path : String) return String is
   begin
      if Path'Length > Root'Length + 1 and then
        Path (Path'First .. Path'First + Root'Length - 1) = Root
      then
         return Path (Path'First + Root'Length + 1 .. Path'Last);
      end if;
      return Path;
   end Relative;

   function Tree_Entries (Root : String; Links : Boolean) return Text_Vectors.Vector is separate;

   function All_Files (Root : String) return Text_Vectors.Vector is
     (Tree_Entries (Root, Links => False));

   function All_Links (Root : String) return Text_Vectors.Vector is
     (Tree_Entries (Root, Links => True));

   function Source_Files (Root : String) return Text_Vectors.Vector is
      Result : Text_Vectors.Vector;
   begin
      for Path of All_Files (Root) loop
         declare
            Name : constant String := To_String (Path);
            Rel  : constant String := "/" & Relative (Root, Name);
         begin
            if (Has_Suffix (Name, ".ads") or else Has_Suffix (Name, ".adb")) and then
              not (Contains (Rel, "/config/") and then
                (Contains (Ada.Directories.Simple_Name (Name), "_config.ads") or else
                 Contains (Ada.Directories.Simple_Name (Name), "_config.adb")))
            then
               Result.Append (Path);
            end if;
         end;
      end loop;
      return Result;
   end Source_Files;

   function Public_Specifications (Root : String) return String is
      Private_Units : Text_Sets.Set;
      Units         : Text_Vectors.Vector;
      Result        : Ada.Strings.Unbounded.Unbounded_String := To_Unbounded_String ([1 => ASCII.LF]);

      function Unit_Name (Path : String) return String is
         Name : String := Lower (Ada.Directories.Base_Name (Path));
      begin
         for C of Name loop
            if C = '-' then C := '.'; end if;
         end loop;
         return Name;
      end Unit_Name;

      --  True when the library unit itself is declared private; context clauses (including private with) and
      --  configuration pragmas before it are skipped.
      function Declares_Private_Unit (Path : String) return Boolean is
         Code     : constant String := Code_Without_Comments_And_Strings (Path);
         Position : Natural := Code'First;

         function Next_Word return String is
            First : Natural;
         begin
            while Position <= Code'Last and then Code (Position) not in 'a' .. 'z' | '0' .. '9' | '_' | ';' loop
               Position := Position + 1;
            end loop;
            First := Position;
            if Position <= Code'Last and then Code (Position) = ';' then
               Position := Position + 1;
               return ";";
            end if;
            while Position <= Code'Last and then Code (Position) in 'a' .. 'z' | '0' .. '9' | '_' loop
               Position := Position + 1;
            end loop;
            return Code (First .. Position - 1);
         end Next_Word;

         procedure Skip_Clause is
         begin
            while Position <= Code'Last loop
               exit when Next_Word = ";";
            end loop;
         end Skip_Clause;
      begin
         loop
            declare
               Word : constant String := Next_Word;
            begin
               if Word = "with" or else Word = "use" or else Word = "pragma" then
                  Skip_Clause;
               elsif Word = "limited" then
                  null;
               elsif Word = "private" then
                  declare
                     Following : constant String := Next_Word;
                  begin
                     if Following = "with" then
                        Skip_Clause;
                     else
                        return True;
                     end if;
                  end;
               else
                  return False;
               end if;
            end;
         end loop;
      end Declares_Private_Unit;

      function Under_Private_Unit (Unit : String) return Boolean is
      begin
         for Index in reverse Unit'Range loop
            if (Unit (Index) = '.' and then
                Private_Units.Contains (To_Unbounded_String (Unit (Unit'First .. Index - 1))))
              or else (Index = Unit'Last and then Private_Units.Contains (To_Unbounded_String (Unit)))
            then
               return True;
            end if;
         end loop;
         return False;
      end Under_Private_Unit;
   begin
      for Path_Value of Source_Files (Root) loop
         declare
            Path : constant String := To_String (Path_Value);
            Rel  : constant String := "/" & Relative (Root, Path);
         begin
            if Has_Suffix (Path, ".ads") and then not Contains (Rel, "/tests/") and then not Contains (Rel, "/test/")
            then
               Units.Append (Path_Value);
               if Declares_Private_Unit (Path) then
                  Private_Units.Include (To_Unbounded_String (Unit_Name (Path)));
               end if;
            end if;
         end;
      end loop;
      for Path_Value of Units loop
         if not Under_Private_Unit (Unit_Name (To_String (Path_Value))) then
            Append (Result, Lower (Ada.Directories.Simple_Name (To_String (Path_Value))) & ASCII.LF);
         end if;
      end loop;
      return To_String (Result);
   end Public_Specifications;

   function Is_Generated_Fingerprint_File (Root, Path : String) return Boolean is
     (Ada_Quality.Project_Inventory.Is_Generated_File (Root, Path));

   function Declares_SPARK (Root : String) return Boolean is
   begin
      for Path of All_Files (Root) loop
         declare
            Name : constant String := Lower (To_String (Path));
         begin
            if (Has_Suffix (Name, ".ads") or else Has_Suffix (Name, ".adb") or else
                Has_Suffix (Name, ".adc") or else Has_Suffix (Name, ".gpr")) and then
              Ada_Code_Has_Token (To_String (Path), "spark_mode")
            then
               return True;
            end if;
         end;
      end loop;
      return False;
   end Declares_SPARK;

   function Hash_Image (Value : Interfaces.Unsigned_64) return String is
      Hex    : constant String := "0123456789abcdef";
      Work   : Interfaces.Unsigned_64 := Value;
      Result : String (1 .. 16);
   begin
      for J in reverse Result'Range loop
         Result (J) := Hex (Natural (Work and 15) + 1);
         Work := Interfaces.Shift_Right (Work, 4);
      end loop;
      return Result;
   end Hash_Image;

   function Toolchain_Fingerprint (Output : String) return String is
      Hash       : Interfaces.Unsigned_64 := 16#CBF29CE484222325#;
      Line_Start : Positive := Output'First;

      function Fingerprint (Banner : String) return String is
         Canonical : constant String := "ada-quality-toolchain-v1:" & Lower (Banner);
      begin
         for C of Canonical loop
            Hash := (Hash xor Interfaces.Unsigned_64 (Character'Pos (C))) * 16#100000001B3#;
         end loop;
         return Hash_Image (Hash);
      end Fingerprint;
   begin
      while Line_Start <= Output'Last loop
         declare
            Newline : constant Natural :=
              Ada.Strings.Fixed.Index (Output, [Ada.Characters.Latin_1.LF], From => Line_Start);
            Raw_Last : constant Natural :=
              (if Newline = 0 then Output'Last else Newline - 1);
            Text_Last : constant Natural :=
              (if Raw_Last >= Line_Start and then Output (Raw_Last) = Ada.Characters.Latin_1.CR
               then Raw_Last - 1 else Raw_Last);
         begin
            if Text_Last >= Line_Start then
               declare
                  Banner : constant String :=
                    Ada.Strings.Fixed.Trim (Output (Line_Start .. Text_Last), Ada.Strings.Both);
               begin
                  if Starts_With (Lower (Banner), "gnatls ") then
                     return Fingerprint (Banner);
                  end if;
               end;
            end if;
            exit when Newline = 0;
            Line_Start := Newline + 1;
         end;
      end loop;
      return "";
   end Toolchain_Fingerprint;

   function Current_Toolchain_Fingerprint (Root : String) return String is
      Alr : constant String := Project_Tools.Processes.Locate_Command
        (Ada_Quality.Tools.Program (Ada_Quality.Tools.Alire));
   begin
      if Alr'Length = 0 then return ""; end if;
      declare
         Run : constant Project_Tools.Processes.Captured_Process :=
           Project_Tools.Processes.Capture
             ("toolchain identity", Root, Alr,
              Project_Tools.Processes.Arguments
                ([Project_Tools.Processes.Argument ("exec"),
                  Project_Tools.Processes.Argument ("--"),
                  Project_Tools.Processes.Argument ("gnatls"),
                  Project_Tools.Processes.Argument ("--version")]),
              Quiet => True);
      begin
         return
           (if Run.Status = 0 then Toolchain_Fingerprint (To_String (Run.Output)) else "");
      end;
   exception
      when others => return "";
   end Current_Toolchain_Fingerprint;

   function Finding_Fingerprint
     (Indicator : Indicator_Id;
      Rule, Path, Message : String;
      Context : String := "") return String is
     (Ada_Quality.Finding_Identity.Create (Indicator, Rule, Path, Message, Context));

   function Artifact_Files (Root : String) return Text_Vectors.Vector is separate;

   function Tree_Fingerprint
     (Root             : String;
      Files            : Text_Vectors.Vector;
      Ignore_Generated : Boolean) return String is separate;

   function Source_Fingerprint (Root : String) return String is
      Files : Text_Vectors.Vector := All_Files (Root);
   begin
      Files.Append_Vector (All_Links (Root));
      Text_Sorting.Sort (Files);
      return Tree_Fingerprint (Root, Files, Ignore_Generated => True);
   end Source_Fingerprint;

   function Project_State_Fingerprint (Root : String) return String is
     (Source_Fingerprint (Root) & ":" &
      Tree_Fingerprint (Root, Artifact_Files (Root), Ignore_Generated => False));

   procedure Copy_State_Tree (Source, Target : String) is separate;

   procedure Add_Finding
     (Item    : in out Indicator_Result;
      Rule    : String;
      Message : String;
      Path    : String := "";
      Line    : Natural := 0;
      Level   : Severity := Medium)
   is
      Fingerprint : constant String :=
        Finding_Fingerprint (Item.Indicator, Rule, Path, Message);
   begin
      Item.Findings.Append
        (Finding'(Indicator => Item.Indicator,
          Rule => To_Unbounded_String (Rule),
          Level => Level,
          Message => To_Unbounded_String (Message),
          Relative_Path => To_Unbounded_String (Path),
          Line => Line,
          Fingerprint => To_Unbounded_String (Fingerprint)));
   end Add_Finding;

   function Passed (Id : Indicator_Id; Summary, Evidence : String) return Indicator_Result is
     (Ada_Quality.Evaluation.Evaluate
        (Id, Succeeded, True, True, Summary, Summary, Evidence));

   function Violated (Id : Indicator_Id; Summary, Evidence : String) return Indicator_Result is
      Result : Indicator_Result := Ada_Quality.Evaluation.Evaluate
        (Id, Succeeded, True, False, Summary, Summary, Evidence);
   begin
      Add_Finding (Result, Image (Id), Summary);
      return Result;
   end Violated;

   function Blocked_Result (Id : Indicator_Id; Summary, Evidence : String) return Indicator_Result is
     (Ada_Quality.Evaluation.Evaluate
        (Id, Blocked, True, False, Summary, Summary, Evidence));

   function Not_Applicable_Result (Id : Indicator_Id; Evidence : String) return Indicator_Result is
     (Ada_Quality.Evaluation.Evaluate
        (Id, Not_Applicable, False, False, "not applicable", "not applicable", Evidence));

   type Review_Waiver is record
      Found         : Boolean := False;
      Valid         : Boolean := False;
      Expired       : Boolean := False;
      Target        : Ada.Strings.Unbounded.Unbounded_String;
      Owner         : Ada.Strings.Unbounded.Unbounded_String;
      Expires       : Ada.Strings.Unbounded.Unbounded_String;
      Justification : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   function Find_Review_Waiver (Data, Rule, Expected_Target : String) return Review_Waiver is
      Prefix : constant String := "aq-waiver: " & Lower (Rule) & " target=";
      Owner_Tag : constant String := " owner=";
      Expires_Tag : constant String := " expires=";
      Justification_Tag : constant String := " justification=";
      Wanted : constant String := Lower (Expected_Target);
      Cursor : Natural := Data'First;

      function Valid_Owner (Text : String) return Boolean is
      begin
         if Text'Length not in 1 .. 64 then return False; end if;
         for C of Text loop
            if C not in 'a' .. 'z' | '0' .. '9' | '-' | '_' | '.' | '@' then return False; end if;
         end loop;
         return True;
      end Valid_Owner;

      function Valid_Date (Text : String) return Boolean is
      begin
         if Text'Length /= 10 or else Text (Text'First + 4) /= '-' or else Text (Text'First + 7) /= '-' then
            return False;
         end if;
         declare
            Stamp : constant Ada.Calendar.Time := Ada.Calendar.Time_Of
              (Integer'Value (Text (Text'First .. Text'First + 3)),
               Integer'Value (Text (Text'First + 5 .. Text'First + 6)),
               Integer'Value (Text (Text'First + 8 .. Text'Last)));
            pragma Unreferenced (Stamp);
         begin
            return True;
         end;
      exception
         when Constraint_Error | Ada.Calendar.Time_Error => return False;
      end Valid_Date;
   begin
      if Data'Length = 0 then return (others => <>); end if;
      while Cursor <= Data'Last loop
         declare
            Stop : Natural := Ada.Strings.Fixed.Index (Data, [ASCII.LF], From => Cursor);
         begin
            if Stop = 0 then Stop := Data'Last + 1; end if;
            declare
               Line : constant String := Lower (Ada.Strings.Fixed.Trim
                 (Data (Cursor .. Stop - 1), Ada.Strings.Both));
            begin
               if Line'Length > 2 and then Line (Line'First .. Line'First + 1) = "--"
               then
                  declare
                     Payload : constant String := Ada.Strings.Fixed.Trim
                       (Line (Line'First + 2 .. Line'Last), Ada.Strings.Both);
                     Owner_At : constant Natural := Ada.Strings.Fixed.Index (Payload, Owner_Tag);
                     Expires_At : constant Natural := Ada.Strings.Fixed.Index (Payload, Expires_Tag);
                     Justification_At : constant Natural := Ada.Strings.Fixed.Index (Payload, Justification_Tag);
                  begin
                     if Payload'Length > Prefix'Length and then
                       Payload (Payload'First .. Payload'First + Prefix'Length - 1) = Prefix and then
                       Owner_At > Payload'First + Prefix'Length
                     then
                        declare
                           Target : constant String := Ada.Strings.Fixed.Trim
                             (Payload (Payload'First + Prefix'Length .. Owner_At - 1), Ada.Strings.Both);
                        begin
                           if Target = Wanted then
                              if Expires_At > Owner_At + Owner_Tag'Length and then
                                Justification_At > Expires_At + Expires_Tag'Length
                              then
                                 declare
                                    Owner : constant String := Payload
                                      (Owner_At + Owner_Tag'Length .. Expires_At - 1);
                                    Expires : constant String := Payload
                                      (Expires_At + Expires_Tag'Length .. Justification_At - 1);
                                    Justification : constant String := Ada.Strings.Fixed.Trim
                                      (Payload (Justification_At + Justification_Tag'Length .. Payload'Last),
                                       Ada.Strings.Both);
                                    Today_Image : constant String := Ada.Calendar.Formatting.Image
                                      (Ada.Calendar.Clock, Include_Time_Fraction => False, Time_Zone => 0);
                                    Expired : constant Boolean := Valid_Date (Expires) and then
                                      Expires < Today_Image (Today_Image'First .. Today_Image'First + 9);
                                 begin
                                    return
                                      (Found => True,
                                       Valid => Valid_Owner (Owner) and then Valid_Date (Expires) and then
                                         Justification'Length > 0 and then not Expired,
                                       Expired => Expired,
                                       Target => To_Unbounded_String (Target),
                                       Owner => To_Unbounded_String (Owner),
                                       Expires => To_Unbounded_String (Expires),
                                       Justification => To_Unbounded_String (Justification));
                                 end;
                              else
                                 return
                                   (Found => True, Target => To_Unbounded_String (Target), others => <>);
                              end if;
                           end if;
                        end;
                     end if;
                  end;
               end if;
            end;
            exit when Stop > Data'Last;
            Cursor := Stop + 1;
         end;
      end loop;
      return (others => <>);
   end Find_Review_Waiver;

   --  Only immutable, file-local facts are shared between scans in this
   --  worker. Findings and their occurrence ordinals are always rebuilt.
   package File_Facts is new Ada.Containers.Indefinite_Ordered_Maps (String, Source_Analysis);

   protected Local_Facts is
      procedure Suspend;
      procedure Lookup (Key : String; Found, Sample : out Boolean; Item : out Source_Analysis);
      procedure Store (Key : String; Item : Source_Analysis);
   private
      Entries : File_Facts.Map;
      Hits : Natural range 0 .. 15 := 0;
      Disabled : Boolean := False;
   end Local_Facts;

   protected body Local_Facts is
      procedure Suspend is
      begin
         Disabled := True;
         Entries.Clear;
      end Suspend;

      procedure Lookup (Key : String; Found, Sample : out Boolean; Item : out Source_Analysis) is
         Position : constant File_Facts.Cursor := Entries.Find (Key);
      begin
         Found := File_Facts.Has_Element (Position);
         Sample := Found and then Hits = 15;
         if Found then
            Hits := (Hits + 1) mod 16;
            Item := File_Facts.Element (Position);
         else
            Item := (Findings => <>, others => 0);
         end if;
      end Lookup;

      procedure Store (Key : String; Item : Source_Analysis) is
      begin
         if Disabled then return; end if;
         if Entries.Length >= 8_192 then Entries.Delete_First; end if;
         Entries.Include (Key, Item);
      end Store;
   end Local_Facts;

   procedure Scan_Source
     (Root            : String;
      Files           : Text_Vectors.Vector;
      Count_Generated : Boolean;
      Policy          : Ada_Quality.Policy.Quality_Policy;
      Result          : out Source_Analysis) is separate;

   function Analyze_Source
     (Root   : String;
      Policy : Ada_Quality.Policy.Quality_Policy) return Source_Analysis
   is
      Result : Source_Analysis;
   begin
      Scan_Source (Root, Source_Files (Root), True, Policy, Result);
      return Result;
   end Analyze_Source;

   function Audit_Waivers
     (Root   : String;
      Policy : Ada_Quality.Policy.Quality_Policy) return Waiver_Audit_Vectors.Vector
   is separate;

   function Safe_Changed_Relative (Path : String) return Boolean is
      Start : Natural := Path'First;
   begin
      if Path = "" or else Path (Path'First) in '/' | '\' then
         return False;
      end if;
      for Index in Path'Range loop
         if Path (Index) in '/' | '\' then
            if Path (Start .. Index - 1) in "" | "." | ".." then
               return False;
            end if;
            Start := Index + 1;
         end if;
      end loop;
      return Start <= Path'Last and then Path (Start .. Path'Last) not in "." | "..";
   end Safe_Changed_Relative;

   procedure Validate_Changed_Components
     (Canonical_Root : String;
      Relative_Path  : String)
   is
      Current : Ada.Strings.Unbounded.Unbounded_String := To_Unbounded_String (Canonical_Root);
      Start   : Natural := Relative_Path'First;
   begin
      for Index in Relative_Path'Range loop
         if Relative_Path (Index) in '/' | '\' then
            Append (Current, "/" & Relative_Path (Start .. Index - 1));
            if Project_Tools.Links.Is_Link (To_String (Current)) then
               raise Constraint_Error with "changed source path traverses a symbolic link";
            end if;
            Start := Index + 1;
         end if;
      end loop;
      Append (Current, "/" & Relative_Path (Start .. Relative_Path'Last));
      if Project_Tools.Links.Is_Link (To_String (Current)) then
         raise Constraint_Error with "changed source path is a symbolic link";
      end if;
   end Validate_Changed_Components;

   function Validated_Changed_Source
     (Canonical_Root : String;
      Relative_Path  : String) return String
   is
      Path : constant String := Ada.Directories.Full_Name (Canonical_Root & "/" & Relative_Path);
      Rel  : constant String := "/" & Relative_Path;
   begin
      if Path'Length <= Canonical_Root'Length
        or else Path (Path'First .. Path'First + Canonical_Root'Length - 1) /= Canonical_Root
        or else Path (Path'First + Canonical_Root'Length) not in '/' | '\'
      then
         raise Constraint_Error with "changed source path escapes the project root";
      elsif not Project_Tools.Files.File_Exists (Path) then
         raise Constraint_Error with "changed source path is not an ordinary file";
      elsif not (Has_Suffix (Lower (Path), ".ads") or else Has_Suffix (Lower (Path), ".adb")) then
         raise Constraint_Error with "changed source path is not Ada source";
      elsif Contains (Rel, "/config/")
        and then (Contains (Ada.Directories.Simple_Name (Path), "_config.ads")
                  or else Contains (Ada.Directories.Simple_Name (Path), "_config.adb"))
      then
         raise Constraint_Error with "generated configuration source is not change-scoped input";
      end if;
      return Path;
   end Validated_Changed_Source;

   function Changed_Source_Files
     (Root    : String;
      Changed : Project_Tools.Files.Path_List) return Text_Vectors.Vector
   is
      Canonical_Root : constant String := Ada.Directories.Full_Name (Root);
      Result         : Text_Vectors.Vector;
   begin
      if Changed'Length > Maximum_Project_Files then
         raise Constraint_Error with "changed source set exceeds maximum file count";
      end if;
      for Value of Changed loop
         declare
            Relative_Path : constant String := To_String (Value);
         begin
            if not Safe_Changed_Relative (Relative_Path) then
               raise Constraint_Error with "changed source path is not project-relative";
            end if;
            Validate_Changed_Components (Canonical_Root, Relative_Path);
            declare
               Path : constant String := Validated_Changed_Source (Canonical_Root, Relative_Path);
            begin
               if not Result.Contains (To_Unbounded_String (Path)) then
                  Result.Append (To_Unbounded_String (Path));
               end if;
            end;
         end;
      end loop;
      Text_Sorting.Sort (Result);
      return Result;
   end Changed_Source_Files;

   function Analyze_Changed_Sources
     (Root    : String;
      Changed : Project_Tools.Files.Path_List;
      Policy  : Ada_Quality.Policy.Quality_Policy) return Source_Analysis
   is
      Canonical_Root : constant String := Ada.Directories.Full_Name (Root);
      Files          : constant Text_Vectors.Vector := Changed_Source_Files (Canonical_Root, Changed);
      Result         : Source_Analysis;
   begin
      Scan_Source (Canonical_Root, Files, False, Policy, Result);
      return Result;
   end Analyze_Changed_Sources;

   function Tool_Result
     (Id      : Indicator_Id;
      Run     : Ada_Quality.Execution.Run_Result;
      Success : String;
      Failure : String) return Indicator_Result
   is
      Evidence : constant String := To_String (Run.Command) & " exit=" & Integer'Image (Run.Exit_Code) &
        (if Run.Truncated then " output-truncated" else "");
      Output : constant String := To_String (Run.Output);
      Diagnostic : constant String :=
        Ada_Quality.Execution.Failure_Diagnostic (Output, AUnit => Id = TST_01);
   begin
      case Run.Status is
         when Ada_Quality.Execution.Spawn_Error =>
            return Blocked_Result (Id, "tool could not be executed", To_String (Run.Output));
         when Ada_Quality.Execution.Timed_Out =>
            return Blocked_Result (Id, "tool timed out", Evidence);
         when Ada_Quality.Execution.Completed =>
            if Run.Exit_Code = 0 then return Passed (Id, Success, Evidence);
            else return Violated (Id, Failure,
              Evidence & (if Diagnostic'Length = 0 then "" else Ada.Characters.Latin_1.LF & Diagnostic)); end if;
      end case;
   end Tool_Result;

   function Inspected_Output_Result
     (Indicator       : Indicator_Id;
      Run             : Ada_Quality.Execution.Run_Result;
      Requirement_Met : Boolean;
      Success          : String;
      Violation        : String) return Indicator_Result
   is
      Evidence : constant String := To_String (Run.Command) & " exit=" & Integer'Image (Run.Exit_Code) &
        (if Run.Truncated then " output-truncated" else "");
   begin
      if Run.Status = Ada_Quality.Execution.Completed and then Run.Exit_Code = 0 and then Run.Truncated then
         return Blocked_Result
           (Indicator, "tool diagnostics were truncated before the requirement could be evaluated", Evidence);
      elsif Run.Status /= Ada_Quality.Execution.Completed or else Run.Exit_Code /= 0 then
         return Tool_Result (Indicator, Run, Success, Violation);
      elsif Requirement_Met then
         return Passed (Indicator, Success, Evidence);
      else
         return Violated (Indicator, Violation, Evidence);
      end if;
   end Inspected_Output_Result;

   function Toolchain_Identified
     (Run : Ada_Quality.Execution.Run_Result) return Boolean is
     (Run.Status = Ada_Quality.Execution.Completed and then
      Run.Exit_Code = 0 and then not Run.Truncated and then
      Toolchain_Fingerprint (To_String (Run.Output))'Length > 0);

   function Run_Tool
     (Root : String;
      Name : String;
      Args : Project_Tools.Processes.Argument_Vectors.Vector;
      P    : Ada_Quality.Policy.Quality_Policy) return Ada_Quality.Execution.Run_Result is
     (Ada_Quality.Execution.Run (Root, Name, Args, P.Process_Timeout_Seconds, P.Maximum_Output_Bytes));

   function Args (Values : Project_Tools.Processes.Argument_Items)
     return Project_Tools.Processes.Argument_Vectors.Vector is
     (Project_Tools.Processes.Arguments (Values));

   function GPR_String (Text : String) return String is
      Result : Ada.Strings.Unbounded.Unbounded_String;
   begin
      for Value of Text loop
         if Value = '"' then Append (Result, """"""); else Append (Result, Value); end if;
      end loop;
      return To_String (Result);
   end GPR_String;

   function GPR_Project_Name (Path : String) return String is
      Code     : constant String := Code_Without_Comments_And_Strings (Path);
      Position : Natural := Code'First;
      Marker   : constant String := "project";

      function Identifier_Character (Value : Character) return Boolean is
        (Value in 'a' .. 'z' | '0' .. '9' or else Value = '_');
   begin
      while Position <= Code'Last loop
         Position := Ada.Strings.Fixed.Index (Code, Marker, From => Position);
         if Position = 0 then return ""; end if;
         declare
            After : Natural := Position + Marker'Length;
         begin
            if (Position = Code'First or else not Identifier_Character (Code (Position - 1))) and then
              (After > Code'Last or else not Identifier_Character (Code (After)))
            then
               while After <= Code'Last and then Code (After) in ' ' | Character'Val (9) |
                 ASCII.CR | ASCII.LF
               loop
                  After := After + 1;
               end loop;
               declare
                  Last : Natural := After;
               begin
                  while Last <= Code'Last and then Identifier_Character (Code (Last)) loop
                     Last := Last + 1;
                  end loop;
                  if Last > After then return Code (After .. Last - 1); end if;
               end;
            end if;
            Position := Position + Marker'Length;
         end;
      end loop;
      return "";
   end GPR_Project_Name;

   function GPR_Has_Compiler_Package (Path : String) return Boolean is
      Code     : constant String := Code_Without_Comments_And_Strings (Path);
      Position : Natural := Code'First;
      Marker   : constant String := "package";

      function Identifier_Character (Value : Character) return Boolean is
        (Value in 'a' .. 'z' | '0' .. '9' or else Value = '_');
   begin
      while Position <= Code'Last loop
         Position := Ada.Strings.Fixed.Index (Code, Marker, From => Position);
         if Position = 0 then return False; end if;
         declare
            After : Natural := Position + Marker'Length;
         begin
            if (Position = Code'First or else not Identifier_Character (Code (Position - 1))) and then
              (After > Code'Last or else not Identifier_Character (Code (After)))
            then
               while After <= Code'Last and then Code (After) in ' ' | Character'Val (9) |
                 ASCII.CR | ASCII.LF
               loop
                  After := After + 1;
               end loop;
               if After + 7 <= Code'Last and then Code (After .. After + 7) = "compiler" and then
                 (After + 8 > Code'Last or else not Identifier_Character (Code (After + 8)))
               then
                  return True;
               end if;
            end if;
            Position := Position + Marker'Length;
         end;
      end loop;
      return False;
   end GPR_Has_Compiler_Package;

   function GPR_Is_Library (Path : String) return Boolean is
      Code     : constant String := Code_Without_Comments_And_Strings (Path);
      Marker   : constant String := "library_name";
      Position : Natural := Code'First;

      function Identifier_Character (Value : Character) return Boolean is
        (Value in 'a' .. 'z' | '0' .. '9' or else Value = '_');
   begin
      --  Every library project names its library; an extending project must then give its own Library_Dir.
      while Position <= Code'Last loop
         Position := Ada.Strings.Fixed.Index (Code, Marker, From => Position);
         if Position = 0 then return False; end if;
         if (Position = Code'First or else not Identifier_Character (Code (Position - 1))) and then
           (Position + Marker'Length > Code'Last or else not Identifier_Character (Code (Position + Marker'Length)))
         then
            return True;
         end if;
         Position := Position + Marker'Length;
      end loop;
      return False;
   end GPR_Is_Library;

   function Warning_Gate_Project (Path : String; Index : Positive) return String is
      Name : constant String := GPR_Project_Name (Path);
      Wrapper : constant String := "Ada_Quality_Warning_Gate_" &
        Ada.Strings.Fixed.Trim (Positive'Image (Index), Ada.Strings.Both);
      Has_Compiler : constant Boolean := GPR_Has_Compiler_Package (Path);
      Parent : constant String := (if Has_Compiler then " extends " & Name & ".Compiler" else "");
      Previous : constant String :=
        (if Has_Compiler then Name & ".Compiler'Trailing_Required_Switches (""Ada"") & " else "");
   begin
      if Name'Length = 0 then
         raise Constraint_Error with "cannot determine GPR project name: " & Path;
      end if;
      --  File-specific Switches replace Default_Switches. Inherit the package so
      --  ISA flags and configuration pragmas survive, then enforce warnings last.
      return "project " & Wrapper & " extends """ & GPR_String (Path) & """ is" & ASCII.LF &
        "   for Object_Dir use """ & Wrapper & "-obj"";" & ASCII.LF &
        "   for Exec_Dir use """ & Wrapper & "-bin"";" & ASCII.LF &
        (if GPR_Is_Library (Path) then "   for Library_Dir use """ & Wrapper & "-lib"";" & ASCII.LF else "") &
        "   package Compiler" & Parent & " is" & ASCII.LF &
        "      for Trailing_Required_Switches (""Ada"") use " & Previous &
        "(""-gnatwa"", ""-gnatwe"");" & ASCII.LF &
        "   end Compiler;" & ASCII.LF & "end " & Wrapper & ";" & ASCII.LF;
   end Warning_Gate_Project;

   function Assess_Subject
     (Project_Id : Natural;
      Root       : String;
      Policy     : Ada_Quality.Policy.Quality_Policy;
      Coverage_Evidence_Enabled : Boolean;
      Context : String;
      Candidate : Candidate_Sources.View;
      Reference : access constant Workspaces.Workspace := null) return Assessment is separate;

   function Assess
     (Project_Id : Natural; Root : String; Policy : Ada_Quality.Policy.Quality_Policy;
      Coverage_Evidence_Enabled : Boolean := True) return Assessment
   is (Assess_Subject (Project_Id, Root, Policy, Coverage_Evidence_Enabled, Root, Candidate_Sources.No_Candidate));

   function Assess_Snapshot
     (Project_Id : Natural; Reference : aliased Workspaces.Workspace; Registered : String;
      Policy : Ada_Quality.Policy.Quality_Policy)
      return Ada_Quality.Types.Assessment
   is (Assess_Subject (Project_Id, Workspaces.Path (Reference), Policy, True, Registered,
                       Candidate_Sources.No_Candidate, Reference'Access));

   function Assess_Candidate
     (Project_Id : Natural; Source : Candidate_Sources.View;
      Policy : Ada_Quality.Policy.Quality_Policy) return Assessment
   is
   begin
      if not Candidate_Sources.Is_Current (Source) then
         raise Candidate_Sources.Incompatible_Candidate with "candidate is unavailable or stale before assessment";
      end if;
      return Assess_Subject
        (Project_Id, Candidate_Sources.Source_Path (Source), Policy, True,
         Candidate_Sources.Registered_Path (Source), Source);
   end Assess_Candidate;
end Ada_Quality.Checks;
