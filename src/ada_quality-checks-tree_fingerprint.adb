with Ada.Streams.Stream_IO;
separate (Ada_Quality.Checks)
   function Tree_Fingerprint
     (Root             : String;
      Files            : Text_Vectors.Vector;
      Ignore_Generated : Boolean) return String
   is
      Hash  : Interfaces.Unsigned_64 := 16#CBF29CE484222325#;
      Total_Bytes : Ada.Directories.File_Size := 0;
      Limit : constant Ada.Directories.File_Size :=
        (if Ignore_Generated then Ada.Directories.File_Size
           (Ada_Quality.Resource_Limits.Maximum_Fingerprint_Total_Bytes)
         else Ada.Directories.File_Size (Ada_Quality.Resource_Limits.Maximum_Aggregate_Bytes));
      File_Limit : constant Ada.Directories.File_Size :=
        Ada.Directories.File_Size (Ada_Quality.Resource_Limits.Maximum_Fingerprint_File_Bytes);

      procedure Add_To_Hash (Text : String) is
      begin
         for C of Text loop
            Hash := (Hash xor Interfaces.Unsigned_64 (Character'Pos (C))) * 16#100000001B3#;
         end loop;
      end Add_To_Hash;

      procedure Add_Field (Text : String) is
         Length_Image : constant String :=
           Ada.Strings.Fixed.Trim (Natural'Image (Text'Length), Ada.Strings.Both);
      begin
         Add_To_Hash (Length_Image & ":" & Text);
      end Add_Field;

      procedure Add_Record (Kind, Name, Content : String) is
      begin
         Add_Field (Kind);
         Add_Field (Name);
         Add_Field (Content);
      end Add_Record;

      procedure Add_Source (Path, Name : String; Size : Natural) is
         package IO renames Ada.Streams.Stream_IO;
         File : IO.File_Type;
         Buffer : Ada.Streams.Stream_Element_Array (1 .. 16_384);
         Last : Ada.Streams.Stream_Element_Offset;
         Count : Natural := 0;
      begin
         Add_Field ("source-file");
         Add_Field (Name);
         Add_To_Hash (Ada.Strings.Fixed.Trim (Size'Image, Ada.Strings.Both) & ":");
         IO.Open (File, IO.In_File, Path);
         while not IO.End_Of_File (File) loop
            IO.Read (File, Buffer, Last);
            if Natural (Last) not in 1 .. Size - Count then
               raise Constraint_Error with "source size changed during fingerprint: " & Name;
            end if;
            for Byte of Buffer (1 .. Last) loop
               Hash := (Hash xor Interfaces.Unsigned_64 (Byte)) * 16#100000001B3#;
            end loop;
            Count := Count + Natural (Last);
         end loop;
         IO.Close (File);
         if Count /= Size then
            raise Constraint_Error with "source truncated during fingerprint: " & Name;
         end if;
      exception
         when others =>  --  AQ: audited exception boundary
            if IO.Is_Open (File) then IO.Close (File); end if;
            raise;
      end Add_Source;
   begin
      Add_Field ("ada-quality-tree-fingerprint-v2");
      for Path of Files loop
         if not Ignore_Generated or else not Is_Generated_Fingerprint_File (Root, To_String (Path)) then
            declare
               Name : constant String := Relative (Root, To_String (Path));
            begin
               if Project_Tools.Links.Is_Link (To_String (Path)) then
                  Add_Record ("symbolic-link", Name, "");
               else
                  declare
                     Size : constant Ada.Directories.File_Size := Ada.Directories.Size (To_String (Path));
                  begin
                     if Ignore_Generated and then Size > File_Limit then
                        raise Constraint_Error with "project file exceeds fingerprint size limit: " & Name;
                     elsif Size > Limit - Total_Bytes then
                        raise Constraint_Error with "project exceeds aggregate fingerprint size limit";
                     end if;
                     Total_Bytes := Total_Bytes + Size;
                     if Ignore_Generated then
                        Add_Source (To_String (Path), Name, Natural (Size));
                     else
                        Add_Record
                          ("artifact-file", Name,
                           Ada.Directories.File_Size'Image (Size) & ":" &
                             Project_Tools.Release_Checks.FNV1A64 (To_String (Path)));
                     end if;
                  end;
               end if;
            end;
         end if;
      end loop;
      return Hash_Image (Hash);
   end Tree_Fingerprint;
