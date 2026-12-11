separate (Ada_Quality.Candidate_Sources)
procedure Copy_Into (Value : View; Target : String) is
   package IO renames Ada.Streams.Stream_IO;

   procedure Copy_One (File : File_Entry) is
      Source : constant String := Source_Path (Value) & "/" & To_String (File.Path);
      Destination : constant String := Target & "/" & To_String (File.Path);
      Input, Output : IO.File_Type;
      Buffer : Ada.Streams.Stream_Element_Array (1 .. 32_768);
      Last : Ada.Streams.Stream_Element_Offset;
      Count : Natural := 0;
   begin
      Check_Path (Source, Directory => False);
      Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Destination));
      Check_Path (Ada.Directories.Containing_Directory (Destination), Directory => True);
      Require (Hostkit.Fs.Kind_Of (Destination) = Hostkit.Fs.Missing_Entry
               and then not Hostkit.Fs.Is_Link (Destination), "candidate staging would replace an existing entry");
      IO.Open (Input, IO.In_File, Source);
      IO.Create (Output, IO.Out_File, Destination);
      while not IO.End_Of_File (Input) loop
         IO.Read (Input, Buffer, Last);
         Require (Natural (Last) <= File.Bytes - Count, "candidate file grew during staging");
         IO.Write (Output, Buffer (1 .. Last));
         Count := Count + Natural (Last);
      end loop;
      IO.Close (Input);
      IO.Close (Output);
      Require (Count = File.Bytes, "candidate file shrank during staging");
      Require (Hostkit.Metadata.Set_Permissions (Destination, 8#600# + File.Executable),
               "cannot preserve staged candidate executable bits");
   exception
      when others =>  --  AQ: audited exception boundary
         --  Close both handles and let the existing workspace owner discard the incomplete private stage.
         if IO.Is_Open (Input) then IO.Close (Input); end if;
         if IO.Is_Open (Output) then IO.Close (Output); end if;
         raise;
   end Copy_One;

   Entries : Hostkit.Directory_Listing.Entry_Vectors.Vector;
begin
   Require (Value.Present, "absent candidate source view");
   Check_Path (Target, Directory => True);
   Require (Target /= Registered_Path (Value) and then not Within (Target, Registered_Path (Value))
            and then Target /= Source_Path (Value) and then not Within (Target, Source_Path (Value)),
            "candidate staging must stay outside the registered and immutable source trees");
   Require (Hostkit.Directory_Listing.List (Target, Entries), "cannot inspect private candidate staging root");
   Require (Entries.Is_Empty, "candidate staging root is not empty");
   Require (Is_Current (Value), "native candidate changed before staging");
   for File of Value.Files loop Copy_One (File); end loop;
   Verify_Staged (Value, Target);
   Require (Is_Current (Value), "native candidate changed during staging");
end Copy_Into;
