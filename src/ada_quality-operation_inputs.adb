with Ada.Environment_Variables;
with Ada.Directories;
with Ada.Streams;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with Ada_Quality.Bounded_Files;
with Ada_Quality.Checks;
with Ada_Quality.Resource_Limits;
with Ada_Quality.Tools;
with Ada_Quality.Types;
with Ada_Quality.Workspaces;
with CryptoLib.Hashes;
with Interfaces;
with Project_Tools.Files;
with Project_Tools.Processes;

package body Ada_Quality.Operation_Inputs is
   use Ada.Strings.Unbounded;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_64;
   use type Checks.Dependency_Evidence_Status;
   package O renames Assessment_Operations;

   procedure Frame (Hash : in out CryptoLib.Hashes.SHA256_Context; Text : String) is
      Size : constant Interfaces.Unsigned_64 := Interfaces.Unsigned_64 (Text'Length);
      Prefix : Ada.Streams.Stream_Element_Array (1 .. 8);
      Bytes : Ada.Streams.Stream_Element_Array (1 .. 4_096);
      Used : Ada.Streams.Stream_Element_Offset := 0;
   begin
      for Index in Prefix'Range loop
         Prefix (Index) := Ada.Streams.Stream_Element
           (Interfaces.Shift_Right (Size, Natural (8 - Index) * 8) and 255);
      end loop;
      CryptoLib.Hashes.Update (Hash, Prefix);
      for Byte of Text loop
         Used := Used + 1;
         Bytes (Used) := Character'Pos (Byte);
         if Used = Bytes'Last then CryptoLib.Hashes.Update (Hash, Bytes); Used := 0; end if;
      end loop;
      if Used > 0 then CryptoLib.Hashes.Update (Hash, Bytes (1 .. Used)); end if;
   end Frame;

   function Finish (Hash : in out CryptoLib.Hashes.SHA256_Context) return String is
      Bytes : constant CryptoLib.Hashes.SHA256_Digest := CryptoLib.Hashes.Finalize (Hash);
      Hex : constant String := "0123456789abcdef";
      Result : String (1 .. 64);
      Index : Positive := 1;
   begin
      for Byte of Bytes loop
         Result (Index) := Hex (Natural (Byte) / 16 + 1);
         Result (Index + 1) := Hex (Natural (Byte) mod 16 + 1);
         Index := Index + 2;
      end loop;
      return Result;
   end Finish;

   function Tool_Digest (Path : String) return String is
      use Ada.Streams.Stream_IO;
      use type Ada.Directories.File_Size;
      Hash : CryptoLib.Hashes.SHA256_Context;
      File : File_Type;
      Buffer : Ada.Streams.Stream_Element_Array (1 .. 16_384);
      Last : Ada.Streams.Stream_Element_Offset;
      Count : Ada.Directories.File_Size := 0;
      Expected : constant Ada.Directories.File_Size := Ada.Directories.Size (Path);
   begin
      if Expected > Ada.Directories.File_Size (Resource_Limits.Maximum_Staging_File_Bytes) then
         raise O.Invalid_Request with "tool executable exceeds profile input limit";
      end if;
      CryptoLib.Hashes.Initialize_SHA256 (Hash);
      Open (File, In_File, Path);
      while not End_Of_File (File) loop
         Read (File, Buffer, Last);
         Count := Count + Ada.Directories.File_Size (Last);
         if Count > Expected then raise O.Invalid_Request with "tool changed while reading profile"; end if;
         CryptoLib.Hashes.Update (Hash, Buffer (1 .. Last));
      end loop;
      Close (File);
      if Count /= Expected then raise O.Invalid_Request with "tool changed while reading profile"; end if;
      return Finish (Hash);
   exception
      when others =>  --  AQ: audited exception boundary
         if Is_Open (File) then Close (File); end if;
         raise;
   end Tool_Digest;

   function Dependencies (Root : String) return String is
      Hash : CryptoLib.Hashes.SHA256_Context;
      Roots : constant Project_Tools.Files.Path_List := Workspaces.Source_Closure (Root);
      Bytes_Read : Natural := 0;
   begin
      CryptoLib.Hashes.Initialize_SHA256 (Hash);
      Frame (Hash, "ada-quality-assessment-dependencies-v1");
      for Crate of Roots loop
         declare
            Path : constant String := To_String (Crate);
            Manifest : constant String := Bounded_Files.Read
              (Path & "/alire.toml", Resource_Limits.Maximum_File_Bytes);
            Lock : constant String := Bounded_Files.Read
              (Path & "/alire/alire.lock", Resource_Limits.Maximum_File_Bytes);
         begin
            if Manifest'Length > Resource_Limits.Maximum_Aggregate_Bytes - Bytes_Read then
               raise O.Invalid_Request with "dependency metadata exceeds aggregate limit";
            end if;
            Bytes_Read := Bytes_Read + Manifest'Length;
            if Lock'Length > Resource_Limits.Maximum_Aggregate_Bytes - Bytes_Read then
               raise O.Invalid_Request with "dependency metadata exceeds aggregate limit";
            end if;
            Bytes_Read := Bytes_Read + Lock'Length;
            if Checks.Dependency_Consistency (Manifest, Lock) /= Checks.Dependency_Consistent then
               raise O.Invalid_Request with "dependency lock evidence is missing or inconsistent";
            end if;
            Frame (Hash, Path);
            Frame (Hash, Manifest);
            Frame (Hash, Lock);
            Frame (Hash, Checks.Source_Fingerprint (Path));
         end;
      end loop;
      return Finish (Hash);
   exception
      when O.Invalid_Request => raise;
      when others =>  --  AQ: audited exception boundary
         raise O.Invalid_Request with "required dependency evidence is unavailable";
   end Dependencies;

   function Profile (Value : Policy.Quality_Policy) return String is
      Hash : CryptoLib.Hashes.SHA256_Context;
      Names : constant Project_Tools.Files.Name_List :=
        [To_Unbounded_String ("PATH"), To_Unbounded_String ("HOME"), To_Unbounded_String ("TMPDIR"),
         To_Unbounded_String ("LANG"), To_Unbounded_String ("LC_ALL"), To_Unbounded_String ("USER"),
         To_Unbounded_String ("LOGNAME"), To_Unbounded_String ("SHELL"), To_Unbounded_String ("XDG_CACHE_HOME"),
         To_Unbounded_String ("XDG_CONFIG_HOME"), To_Unbounded_String ("XDG_DATA_HOME"),
         To_Unbounded_String ("ALIRE_SETTINGS_DIR")];
   begin
      CryptoLib.Hashes.Initialize_SHA256 (Hash);
      Frame (Hash, "ada-quality-assessment-profile-v1");
      Frame (Hash, "checks-assess-full-v1;coverage-evidence=true;workspace=isolated;environment=clean-v1");
      Frame (Hash, Policy.Render (Value));
      for Id in Types.Indicator_Id loop Frame (Hash, Types.Image (Id)); end loop;
      for Name of Names loop
         declare
            Key : constant String := To_String (Name);
            Present : constant Boolean := Ada.Environment_Variables.Exists (Key);
            Text : constant String := Ada.Environment_Variables.Value (Key, "");
         begin
            if Text'Length > Resource_Limits.Maximum_Security_Metadata_Bytes then
               raise O.Invalid_Request with "execution environment field exceeds its limit";
            end if;
            Frame (Hash, Key);
            Frame (Hash, (if Present then "present" else "absent"));
            Frame (Hash, Text);
         end;
      end loop;
      for Id in Tools.Tool_Id loop
         declare
            Path : constant String := Project_Tools.Processes.Locate_Command (Tools.Program (Id));
         begin
            Frame (Hash, Tools.Program (Id));
            Frame (Hash, Path);
            Frame (Hash, (if Path = "" then "unavailable" else Tool_Digest (Path)));
         end;
      end loop;
      return Finish (Hash);
   end Profile;

   function Match
     (Request : O.Assessment_Request; Value : Policy.Quality_Policy) return Boolean
   is
      Root : constant String := To_String (Request.Project_Path);
   begin
      return Request.Source_Fingerprint = Checks.Source_Fingerprint (Root)
        and then Request.Policy_Fingerprint = Policy.Fingerprint (Value)
        and then Request.Toolchain_Fingerprint = Checks.Current_Toolchain_Fingerprint (Root)
        and then Request.Dependency_Fingerprint = Dependencies (Root)
        and then Request.Profile_Fingerprint = Profile (Value);
   end Match;
end Ada_Quality.Operation_Inputs;
