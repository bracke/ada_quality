with Ada.Directories;
with Ada.Containers.Vectors;
with Ada.Characters.Latin_1;
with Ada.Strings.Fixed;
with Hostkit.FS;
with Project_Tools.Links;
with Ada_Quality.Project_Inventory;
with Ada_Quality.Bounded_Files;
with Ada_Quality.Resource_Limits;

package body Ada_Quality.Workspaces is
   --  AQ-WAIVER: SRC-03 target=copy_tree owner=aq expires=2027-11-21 justification=copy-budget-boundary
   use Ada.Strings.Unbounded;
   use type Ada.Directories.File_Kind;
   use type Ada.Directories.File_Size;

   package Path_Vectors is new Ada.Containers.Vectors
     (Index_Type => Positive, Element_Type => Ada.Strings.Unbounded.Unbounded_String);

   procedure Traverse
     (Item : in out Workspace; Source : String; Identity : String;
      Copy_Sources : Boolean; Sources : out Path_Vectors.Vector;
      Candidate : Candidate_Sources.View := Candidate_Sources.No_Candidate;
      Private_Build : Boolean := False) is
      Canonical_Source : constant String := Ada.Directories.Full_Name (Source);
      Has_Candidate : constant Boolean := Candidate_Sources.Identity (Candidate)'Length > 0;
      Seen : Path_Vectors.Vector;
      Copied_Files : Natural := 0;
      Copied_Bytes : Ada.Directories.File_Size := 0;

      function Candidate_Path (Original : String) return String is
      begin
         if Has_Candidate and then Original = Canonical_Source then
            return Candidate_Sources.Source_Path (Candidate);
         elsif Has_Candidate and then Original'Length > Canonical_Source'Length
           and then Original (Original'First .. Original'First + Canonical_Source'Length - 1) = Canonical_Source
           and then Original (Original'First + Canonical_Source'Length) = '/'
         then
            return Candidate_Sources.Source_Path (Candidate)
              & Original (Original'First + Canonical_Source'Length .. Original'Last);
         end if;
         return Original;
      end Candidate_Path;

      procedure Account_File (Path : String) is
         Size : constant Ada.Directories.File_Size := Ada.Directories.Size (Path);
      begin
         if Copied_Files = Ada_Quality.Resource_Limits.Maximum_Project_Files then
            raise Workspace_Error with "workspace exceeds maximum file count";
         elsif Size > Ada.Directories.File_Size
           (Ada_Quality.Resource_Limits.Maximum_Staging_File_Bytes)
         then
            raise Workspace_Error with "workspace file exceeds maximum size: " & Path;
         elsif Copied_Bytes > Ada.Directories.File_Size
           (Ada_Quality.Resource_Limits.Maximum_Staging_Aggregate_Bytes) - Size
         then
            raise Workspace_Error with "workspace exceeds aggregate byte limit";
         end if;
         Copied_Files := Copied_Files + 1;
         Copied_Bytes := Copied_Bytes + Size;
      end Account_File;

      procedure Copy_Coverage_Evidence (From, Into : String) is
         procedure Copy_One (Name : String) is
            Source_Path : constant String := Project_Tools.Files.Join (From, Name);
         begin
            if Project_Tools.Files.File_Exists (Source_Path) then
               Account_File (Source_Path);
               Ada.Directories.Create_Path (Into);
               Ada.Directories.Copy_File
                 (Source_Path, Project_Tools.Files.Join (Into, Name), Form => "mode=overwrite");
            end if;
         end Copy_One;
      begin
         for Name of Ada_Quality.Project_Inventory.Coverage_Evidence_Files loop
            Copy_One (To_String (Name));
         end loop;
      end Copy_Coverage_Evidence;

      procedure Stage_File (Source_Path, Target_Path : String; Dependency : Boolean) is
      begin
         Account_File (Source_Path);
         --  Never link from the checkout. Only a second traversal of an
         --  owned workspace can take this path. Publication rehashes the
         --  reference, so in-place mutations of shared bytes are detected.
         if Private_Build and then Dependency
           and then Hostkit.FS.Create_Hard_Link (Source_Path, Target_Path)
         then
            return;
         end if;
         Ada.Directories.Copy_File (Source_Path, Target_Path, Form => "mode=overwrite");
      end Stage_File;

      procedure Copy_Tree (From, Into : String; Depth : Positive; Dependency : Boolean) is
         Search      : Ada.Directories.Search_Type;
         Search_Open : Boolean := False;
         Item        : Ada.Directories.Directory_Entry_Type;
      begin
         if Depth > Ada_Quality.Resource_Limits.Maximum_Tree_Depth then
            raise Workspace_Error with "workspace exceeds maximum directory depth";
         elsif Project_Tools.Links.Is_Link (From) then
            raise Workspace_Error with "symbolic link rejected while staging: " & From;
         end if;
         Ada.Directories.Create_Path (Into);
         Ada.Directories.Start_Search (Search, From, "");
         Search_Open := True;
         while Ada.Directories.More_Entries (Search) loop
            Ada.Directories.Get_Next_Entry (Search, Item);
            declare
               Name        : constant String := Ada.Directories.Simple_Name (Item);
               Source_Path : constant String := From & "/" & Name;
               Target_Path : constant String := Into & "/" & Name;
            begin
               if Name = "." or else Name = ".." or else
                 Ada_Quality.Project_Inventory.Is_Excluded_Staging_Directory (Name)
               then
                  null;
               elsif Project_Tools.Links.Is_Link (Source_Path) then
                  raise Workspace_Error with "symbolic link rejected while staging: " & Source_Path;
               elsif Name = "coverage" and then
                 Ada.Directories.Kind (Item) = Ada.Directories.Directory
               then
                  Copy_Coverage_Evidence (Source_Path, Target_Path);
               elsif Name = "alire" and then Ada.Directories.Kind (Item) = Ada.Directories.Directory then
                  declare
                     Lockfile : constant String := Source_Path & "/alire.lock";
                  begin
                     if Project_Tools.Files.File_Exists (Lockfile) then
                        Account_File (Lockfile);
                        Ada.Directories.Create_Path (Target_Path);
                        Ada.Directories.Copy_File
                          (Lockfile, Target_Path & "/alire.lock", Form => "mode=overwrite");
                     end if;
                  end;
               elsif Ada.Directories.Kind (Item) = Ada.Directories.Directory then
                  Copy_Tree (Source_Path, Target_Path, Depth + 1, Dependency);
               elsif Ada.Directories.Kind (Item) = Ada.Directories.Ordinary_File and then
                 not Ada_Quality.Project_Inventory.Is_Generated_File (Canonical_Source, Source_Path)
               then
                  Stage_File (Source_Path, Target_Path, Dependency);
               end if;
            end;
         end loop;
         Ada.Directories.End_Search (Search);
         Search_Open := False;
      exception
         when others =>  --  AQ: audited exception boundary
            if Search_Open then Ada.Directories.End_Search (Search); end if;
            raise;
      end Copy_Tree;

      function Seen_Before (Path : String) return Boolean is
      begin
         for Value of Seen loop
            if To_String (Value) = Path then return True; end if;
         end loop;
         return False;
      end Seen_Before;

      function Inside_Staging_Root (Candidate : String) return Boolean is
         Root : constant String := Ada.Directories.Full_Name
           (Ada_Quality.Temporary_Directories.Path (Item.Scratch));
         Full : constant String := Ada.Directories.Full_Name (Candidate);
      begin
         return Full = Root or else
           (Full'Length > Root'Length and then
            Full (Full'First .. Full'First + Root'Length - 1) = Root and then
            Full (Full'First + Root'Length) = '/');
      end Inside_Staging_Root;

      function Repository_Root (Path : String) return String is
         Current : Unbounded_String := To_Unbounded_String (Ada.Directories.Full_Name (Path));
      begin
         loop
            declare
               Here   : constant String := To_String (Current);
               Marker : constant String := Here & "/.git";
               Parent : constant String := Ada.Directories.Containing_Directory (Here);
            begin
               if Project_Tools.Files.File_Exists (Marker & "/HEAD") or else
                 Project_Tools.Files.File_Exists (Marker)
               then
                  return Here;
               elsif Parent = Here or else Parent'Length = 0 then
                  return "";
               end if;
               Current := To_Unbounded_String (Parent);
            end;
         end loop;
      exception
         when others =>  --  A malformed or inaccessible parent is not a repository contract.
            return "";
      end Repository_Root;

      function Staged_Repository_Root
        (Repository, Crate, Staged_Crate : String) return String
      is
         Source_Path : Unbounded_String := To_Unbounded_String (Crate);
         Staged_Path : Unbounded_String := To_Unbounded_String (Staged_Crate);
      begin
         while To_String (Source_Path) /= Repository loop
            declare
               Source_Parent : constant String :=
                 Ada.Directories.Containing_Directory (To_String (Source_Path));
               Staged_Parent : constant String :=
                 Ada.Directories.Containing_Directory (To_String (Staged_Path));
            begin
               if Source_Parent = To_String (Source_Path) then
                  raise Workspace_Error with "local pin repository does not contain its crate";
               end if;
               Source_Path := To_Unbounded_String (Source_Parent);
               Staged_Path := To_Unbounded_String (Staged_Parent);
            end;
         end loop;
         if not Inside_Staging_Root (To_String (Staged_Path)) then
            raise Workspace_Error with
              "local pin repository must remain inside the isolated staging container";
         end if;
         return To_String (Staged_Path);
      end Staged_Repository_Root;

      procedure Copy_Crate (From, Into : String; Pin_Depth : Positive);

      procedure Copy_Pins
        (Canonical, Into, Manifest : String;
         Pin_Depth : Positive)
      is
         Data : constant String := Ada_Quality.Bounded_Files.Read
           (Manifest, Ada_Quality.Resource_Limits.Maximum_File_Bytes);
         type Section_Kind is (Other_Section, Pins_Section, Solution_Link_Section);
         Section         : Section_Kind := Other_Section;
         Multiline_Quote : Character := Character'Val (0);
         Pending_Link    : Unbounded_String;
         Remote_Link     : Boolean := False;

         function Key_Character (Value : Character) return Boolean is
           (Value in 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' or else Value in '_' | '-');

         procedure Copy_Pin (Relative : String) is
         begin
            if Relative'Length = 0 or else Relative (Relative'First) = '/' then
               raise Workspace_Error with
                 "local pin path must remain inside the isolated staging container";
            end if;
            declare
               Dependency        : constant String := Ada.Directories.Full_Name (Canonical & "/" & Relative);
               Staged_Dependency : constant String := Ada.Directories.Full_Name (Into & "/" & Relative);
            begin
               if not Inside_Staging_Root (Staged_Dependency) then
                  raise Workspace_Error with
                    "local pin path must remain inside the isolated staging container";
               elsif not Project_Tools.Files.Directory_Exists (Dependency) then
                  raise Workspace_Error with "local pin target is not a directory: " & Dependency;
               elsif Project_Tools.Links.Is_Link (Dependency) then
                  raise Workspace_Error with "local pin target is a symbolic link: " & Dependency;
               end if;
               if Pin_Depth = Ada_Quality.Resource_Limits.Maximum_Tree_Depth then
                  raise Workspace_Error with "local pin graph exceeds maximum depth";
               end if;
               Copy_Crate (Dependency, Staged_Dependency, Pin_Depth + 1);
            end;
         end Copy_Pin;

         function Trim (Text : String) return String is
           (Ada.Strings.Fixed.Trim (Text, Ada.Strings.Both));

         procedure Skip_Whitespace (Text : String; Position : in out Natural) is
         begin
            while Position <= Text'Last and then Text (Position) in ' ' | Character'Val (9) |
              Ada.Characters.Latin_1.CR
            loop
               Position := Position + 1;
            end loop;
         end Skip_Whitespace;

         function Triple_At (Text : String; Position : Positive; Quote : Character) return Boolean is
           (Position + 2 <= Text'Last and then Text (Position .. Position + 2) = [Quote, Quote, Quote]);

         function Sanitized (Line : String) return String is
            Result   : String := Line;
            Position : Natural := Line'First;
            Quote    : Character := Character'Val (0);
            Escaped  : Boolean := False;
         begin
            while Position <= Line'Last loop
               if Multiline_Quote /= Character'Val (0) then
                  if Triple_At (Line, Position, Multiline_Quote) then
                     Result (Position .. Position + 2) := [others => ' '];
                     Position := Position + 3;
                     Multiline_Quote := Character'Val (0);
                  else
                     Result (Position) := ' ';
                     Position := Position + 1;
                  end if;
               elsif Quote /= Character'Val (0) then
                  if Line (Position) = Quote and then (Quote = ''' or else not Escaped) then
                     Quote := Character'Val (0);
                     Escaped := False;
                  elsif Quote = '"' then
                     Escaped := Line (Position) = '\' and then not Escaped;
                  end if;
                  Position := Position + 1;
               elsif Line (Position) = '#' then
                  Result (Position .. Result'Last) := [others => ' '];
                  exit;
               elsif Line (Position) in ''' | '"' and then Triple_At (Line, Position, Line (Position)) then
                  Multiline_Quote := Line (Position);
                  Result (Position .. Position + 2) := [others => ' '];
                  Position := Position + 3;
               elsif Line (Position) in ''' | '"' then
                  Quote := Line (Position);
                  Escaped := False;
                  Position := Position + 1;
               else
                  Position := Position + 1;
               end if;
            end loop;
            if Quote /= Character'Val (0) then
               raise Workspace_Error with "unterminated TOML string in " & Manifest;
            end if;
            return Result;
         end Sanitized;

         function Compact (Text : String) return String is
            Result : Unbounded_String;
         begin
            for Value of Text loop
               if Value not in ' ' | Character'Val (9) | Ada.Characters.Latin_1.CR then
                  Append (Result, Value);
               end if;
            end loop;
            return To_String (Result);
         end Compact;

         function Hex_Value (Value : Character) return Natural is
         begin
            if Value in '0' .. '9' then
               return Character'Pos (Value) - Character'Pos ('0');
            elsif Value in 'a' .. 'f' then
               return Character'Pos (Value) - Character'Pos ('a') + 10;
            elsif Value in 'A' .. 'F' then
               return Character'Pos (Value) - Character'Pos ('A') + 10;
            end if;
            raise Workspace_Error with "invalid Unicode escape in local pin path in " & Manifest;
         end Hex_Value;

         procedure Append_UTF8 (Result : in out Unbounded_String; Code : Natural) is
         begin
            if Code > 16#10FFFF# or else Code in 16#D800# .. 16#DFFF# then
               raise Workspace_Error with "invalid Unicode scalar in local pin path in " & Manifest;
            elsif Code <= 16#7F# then
               Append (Result, Character'Val (Code));
            elsif Code <= 16#7FF# then
               Append (Result, Character'Val (16#C0# + Code / 64));
               Append (Result, Character'Val (16#80# + Code mod 64));
            elsif Code <= 16#FFFF# then
               Append (Result, Character'Val (16#E0# + Code / 4_096));
               Append (Result, Character'Val (16#80# + (Code / 64) mod 64));
               Append (Result, Character'Val (16#80# + Code mod 64));
            else
               Append (Result, Character'Val (16#F0# + Code / 262_144));
               Append (Result, Character'Val (16#80# + (Code / 4_096) mod 64));
               Append (Result, Character'Val (16#80# + (Code / 64) mod 64));
               Append (Result, Character'Val (16#80# + Code mod 64));
            end if;
         end Append_UTF8;

         procedure Append_Escape
           (Result   : in out Unbounded_String;
            Line     : String;
            Position : in out Natural)
         is
         begin
            case Line (Position) is
               when 'b' => Append (Result, Character'Val (8));
               when 't' => Append (Result, Character'Val (9));
               when 'n' => Append (Result, Ada.Characters.Latin_1.LF);
               when 'f' => Append (Result, Character'Val (12));
               when 'r' => Append (Result, Ada.Characters.Latin_1.CR);
               when '"' => Append (Result, '"');
               when '\' => Append (Result, '\');
               when 'u' | 'U' =>
                  declare
                     Count : constant Positive := (if Line (Position) = 'u' then 4 else 8);
                     Code  : Natural := 0;
                  begin
                     if Position + Count > Line'Last then
                        raise Workspace_Error with
                          "truncated Unicode escape in local pin path in " & Manifest;
                     end if;
                     for Index in Position + 1 .. Position + Count loop
                        Code := Code * 16 + Hex_Value (Line (Index));
                     end loop;
                     Append_UTF8 (Result, Code);
                     Position := Position + Count;
                  end;
               when others =>
                  raise Workspace_Error with "unsupported escape in local pin path in " & Manifest;
            end case;
         end Append_Escape;

         function Decode_String
           (Line : String;
            First : Positive;
            Last : out Natural) return String
         is
            Quote    : constant Character := Line (First);
            Position : Natural := First + 1;
            Escaped  : Boolean := False;
            Result   : Unbounded_String;
         begin
            Last := 0;
            if Quote not in ''' | '"' or else Triple_At (Line, First, Quote) then
               raise Workspace_Error with "local pin path must be a single-line TOML string in " & Manifest;
            end if;
            while Position <= Line'Last loop
               if Quote = ''' then
                  if Line (Position) = Quote then
                     Last := Position;
                     return To_String (Result);
                  end if;
                  Append (Result, Line (Position));
                  Position := Position + 1;
               elsif not Escaped and then Line (Position) = Quote then
                  Last := Position;
                  return To_String (Result);
               elsif not Escaped and then Line (Position) = '\' then
                  Escaped := True;
                  Position := Position + 1;
               elsif Escaped then
                  Append_Escape (Result, Line, Position);
                  Escaped := False;
                  Position := Position + 1;
               else
                  Append (Result, Line (Position));
                  Position := Position + 1;
               end if;
            end loop;
            raise Workspace_Error with "unterminated local pin path in " & Manifest;
         end Decode_String;

         function Value_Position (Line, Key_Name : String) return Natural is
            Position : Natural := Line'First;

            function Value_After_Key (After_Key : Natural) return Natural is
               Cursor : Natural := After_Key;
            begin
               Skip_Whitespace (Line, Cursor);
               if Cursor <= Line'Last and then Line (Cursor) = '=' then
                  Cursor := Cursor + 1;
                  Skip_Whitespace (Line, Cursor);
                  return Cursor;
               end if;
               return 0;
            end Value_After_Key;
         begin
            while Position <= Line'Last loop
               if Line (Position) in ''' | '"' then
                  declare
                     Last : Natural;
                     Key  : constant String := Decode_String (Line, Position, Last);
                  begin
                     if Key = Key_Name then
                        declare
                           Value : constant Natural := Value_After_Key (Last + 1);
                        begin
                           if Value > 0 then return Value; end if;
                        end;
                     end if;
                     Position := Last + 1;
                  end;
               elsif Position + Key_Name'Length - 1 <= Line'Last and then
                 Line (Position .. Position + Key_Name'Length - 1) = Key_Name and then
                 (Position = Line'First or else not Key_Character (Line (Position - 1))) and then
                 (Position + Key_Name'Length - 1 = Line'Last or else
                  not Key_Character (Line (Position + Key_Name'Length)))
               then
                  declare
                     Value : constant Natural := Value_After_Key (Position + Key_Name'Length);
                  begin
                     if Value > 0 then return Value; end if;
                  end;
                  Position := Position + Key_Name'Length;
               else
                  Position := Position + 1;
               end if;
            end loop;
            return 0;
         end Value_Position;

         procedure Finish_Section is
         begin
            if Section = Solution_Link_Section and then Length (Pending_Link) > 0 and then not Remote_Link then
               Copy_Pin (To_String (Pending_Link));
            end if;
            Pending_Link := Null_Unbounded_String;
            Remote_Link := False;
         end Finish_Section;

         procedure Process_Line (Raw_Line : String) is
            Line       : constant String := Sanitized (Raw_Line);
            Clean      : constant String := Trim (Line);
            Header     : constant String := Compact (Clean);
            Value_At   : Natural;
         begin
            if Clean'Length = 0 then return; end if;
            if Clean (Clean'First) = '[' then
               Finish_Section;
               if Header = "[[pins]]" then
                  Section := Pins_Section;
               elsif Header = "[solution.state.link]" then
                  Section := Solution_Link_Section;
               else
                  Section := Other_Section;
               end if;
               return;
            end if;
            if Multiline_Quote /= Character'Val (0) or else Section = Other_Section then return; end if;
            if Section = Solution_Link_Section and then Value_Position (Line, "url") > 0 then
               Remote_Link := True;
            end if;
            Value_At := Value_Position (Line, "path");
            if Value_At > 0 then
               if Value_At > Line'Last then
                  raise Workspace_Error with "missing local pin path in " & Manifest;
               end if;
               declare
                  Last : Natural;
                  Value : constant String := Decode_String (Line, Value_At, Last);
               begin
                  if Section = Pins_Section then
                     Copy_Pin (Value);
                  else
                     Pending_Link := To_Unbounded_String (Value);
                  end if;
               end;
            end if;
         end Process_Line;
      begin
         if not Copy_Sources then Account_File (Manifest); end if;
         if Data'Length > 0 then
            declare
               Start : Positive := Data'First;
            begin
               for Position in Data'Range loop
                  if Data (Position) = Ada.Characters.Latin_1.LF then
                     Process_Line ((if Position = Start then "" else Data (Start .. Position - 1)));
                     Start := Position + 1;
                  end if;
               end loop;
               if Start <= Data'Last then Process_Line (Data (Start .. Data'Last)); end if;
            end;
         end if;
         if Multiline_Quote /= Character'Val (0) then
            raise Workspace_Error with "unterminated multiline TOML string in " & Manifest;
         end if;
         Finish_Section;
      end Copy_Pins;

      procedure Copy_Crate
        (From, Into : String;
         Pin_Depth : Positive)
      is
         Canonical  : constant String := Ada.Directories.Full_Name (From);
         Source_Path : constant String := Candidate_Path (Canonical);
         Repository : constant String :=
           (if Has_Candidate and then Source_Path /= Canonical then "" else Repository_Root (Canonical));
         Copy_From  : constant String := (if Repository'Length = 0 then Source_Path else Repository);
         Copy_Into  : constant String :=
           (if Repository'Length = 0 then Into
            else Staged_Repository_Root (Repository, Canonical, Into));
         Manifest   : constant String := Project_Tools.Files.Join (Source_Path, "alire.toml");
         Lockfile   : constant String := Project_Tools.Files.Join (Canonical, "alire/alire.lock");

         procedure Copy_Subcrate_Pins (Name : String) is
            Directory : constant String := Source_Path & "/" & Name;
            File : constant String := Directory & "/alire.toml";
         begin
            if Project_Tools.Links.Is_Link (Directory) or else Project_Tools.Links.Is_Link (File) then
               raise Workspace_Error with "linked subcrate manifest rejected";
            elsif Project_Tools.Files.File_Exists (File) then
               Copy_Pins (Canonical & "/" & Name, Into & "/" & Name, File, Pin_Depth);
            end if;
         end Copy_Subcrate_Pins;

         procedure Copy_Lock is
         begin
            if not Project_Tools.Files.File_Exists (Lockfile) then return; end if;
            if Project_Tools.Links.Is_Link (Canonical & "/alire") or else Project_Tools.Links.Is_Link (Lockfile) then
               raise Workspace_Error with "linked candidate dependency lock rejected";
            end if;
            Account_File (Lockfile);
            Ada.Directories.Create_Path (Into & "/alire");
            Ada.Directories.Copy_File (Lockfile, Into & "/alire/alire.lock", Form => "mode=overwrite");
         end Copy_Lock;

         procedure Copy_Files is
         begin
            if Has_Candidate and then Canonical = Canonical_Source then
               Ada.Directories.Create_Path (Into);
               Candidate_Sources.Copy_Into (Candidate, Into);
            elsif not Project_Tools.Files.Exists (Copy_Into) then
               Copy_Tree (Copy_From, Copy_Into, 1, Pin_Depth > 1);
            end if;
            if Has_Candidate then Copy_Lock; end if;
         end Copy_Files;
      begin
         if Seen_Before (Canonical) then
            if Copy_Sources and then not Project_Tools.Files.Exists (Copy_Into) then
               Copy_Tree (Copy_From, Copy_Into, 1, Pin_Depth > 1);
            end if;
            return;
         end if;
         if Natural (Seen.Length) >= Ada_Quality.Resource_Limits.Maximum_Project_Files then
            raise Workspace_Error with "local pin graph exceeds maximum crate count";
         end if;
         Seen.Append (To_Unbounded_String (Canonical));
         if Copy_Sources then Copy_Files; end if;
         if Project_Tools.Files.File_Exists (Manifest) then
            Copy_Pins (Canonical, Into, Manifest, Pin_Depth);
         end if;
         if Project_Tools.Files.File_Exists (Lockfile) then
            Copy_Pins (Canonical, Into, Lockfile, Pin_Depth);
         end if;
         --  Bind the manifests used for the suite and release builds to the same dependency closure.
         if Pin_Depth = 1 then
            Copy_Subcrate_Pins ("tests");
            Copy_Subcrate_Pins ("tools");
         end if;
      end Copy_Crate;
   begin
      Cleanup (Item);
      if Project_Tools.Links.Is_Link (Source) then
         raise Workspace_Error with "symbolic project root rejected during dependency traversal";
      end if;
      if Has_Candidate and then Candidate_Sources.Registered_Path (Candidate) /= Canonical_Source then
         raise Workspace_Error with "candidate staging context does not match the registered project";
      end if;
      Ada_Quality.Temporary_Directories.Create (Item.Scratch, "ada-quality-stage-" & Identity);
      declare
         Target : constant String := Ada_Quality.Temporary_Directories.Child
           (Item.Scratch, Ada.Directories.Simple_Name (Canonical_Source));
      begin
         Copy_Crate (Canonical_Source, Target, 1);
         Item.Root := To_Unbounded_String (Target);
         Sources := Seen;
      end;
   exception
      when others =>  --  AQ: audited exception boundary
         Ada_Quality.Temporary_Directories.Cleanup (Item.Scratch);
         Item.Root := Null_Unbounded_String;
         raise;
   end Traverse;

   procedure Prepare (Item : in out Workspace; Source : String; Identity : String) is
      Sources : Path_Vectors.Vector;
   begin
      Traverse (Item, Source, Identity, True, Sources);
   end Prepare;

   procedure Prepare_Build (Item : in out Workspace; Reference : Workspace; Identity : String) is
      Sources : Path_Vectors.Vector;
   begin
      if not Is_Active (Reference) then raise Workspace_Error with "inactive assessment snapshot"; end if;
      Traverse (Item, Path (Reference), Identity, True, Sources, Private_Build => True);
   end Prepare_Build;

   procedure Prepare_Candidate
     (Item : in out Workspace; Value : Candidate_Sources.View; Identity : String)
   is
      Sources : Path_Vectors.Vector;
   begin
      if Candidate_Sources.Identity (Value)'Length = 0 then
         raise Workspace_Error with "candidate staging requires immutable source evidence";
      end if;
      Traverse (Item, Candidate_Sources.Registered_Path (Value), Identity, True, Sources, Value);
      Candidate_Sources.Verify_Staged (Value, Path (Item));
   exception
      when others =>  --  AQ: audited exception boundary
         Cleanup (Item);
         raise;
   end Prepare_Candidate;

   function Source_Closure
     (Source : String; Candidate : Candidate_Sources.View := Candidate_Sources.No_Candidate)
      return Project_Tools.Files.Path_List
   is
      Item : Workspace;
      Sources : Path_Vectors.Vector;
   begin
      Traverse (Item, Source, "dependency-inspection", False, Sources, Candidate);
      declare
         Result : Project_Tools.Files.Path_List (1 .. Natural (Sources.Length));
      begin
         for Index in Result'Range loop Result (Index) := Sources (Index); end loop;
         return Result;
      end;
   end Source_Closure;

   procedure Remove_Test_Tree (Item : Workspace) is
   begin
      Ada_Quality.Temporary_Directories.Remove_Child (Item.Scratch, Ada.Directories.Simple_Name (Path (Item)));
   end Remove_Test_Tree;

   procedure Cleanup (Item : in out Workspace) is
   begin
      Ada_Quality.Temporary_Directories.Cleanup (Item.Scratch);
      Item.Root := Null_Unbounded_String;
   end Cleanup;

   function Path (Item : Workspace) return String is (To_String (Item.Root));

   function Scratch_Path (Item : Workspace; Name : String) return String is
     (Ada_Quality.Temporary_Directories.Child (Item.Scratch, Name));

   function Is_Active (Item : Workspace) return Boolean is
     (Ada_Quality.Temporary_Directories.Is_Active (Item.Scratch));
end Ada_Quality.Workspaces;
