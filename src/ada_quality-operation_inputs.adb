with Ada.Environment_Variables;
with Ada.Directories;
with Ada.Streams;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with Ada_Quality.Bounded_Files;
with Ada_Quality.Checks;
with Ada_Quality.Documentation_Profiles;
with Ada_Quality.Resource_Limits;
with Ada_Quality.Tools;
with Ada_Quality.Types;

with CryptoLib.Hashes;
with Interfaces;
with Project_Tools.Files;
with Project_Tools.Processes;

package body Ada_Quality.Operation_Inputs is
   use Ada.Strings.Unbounded;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_64;
   use type Checks.Dependency_Evidence_Status;
   use type Assessment_Operations.Assessment_Scope;
   use type Assessment_Operations.Manifest_Digest;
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

   function Dependency_Digest
     (Root : String; Candidate : Candidate_Sources.View; Registered : String) return String
   is
      Hash : CryptoLib.Hashes.SHA256_Context;
      Roots : constant Project_Tools.Files.Path_List := Workspaces.Source_Closure (Root, Candidate);
      Bytes_Read : Natural := 0;
      Has_Candidate : constant Boolean := Candidate_Sources.Identity (Candidate)'Length > 0;

      function Bound_Path (Path : String) return String is
         Parent : constant String := Ada.Directories.Containing_Directory (Root);
      begin
         if Registered = "" then return Path; end if;
         --  Traversal preserves the relative layout of every local pin. Only
         --  replace the private parent, never resolve a pin back into live files.
         if Path'Length <= Parent'Length
           or else Path (Path'First .. Path'First + Parent'Length) /= Parent & "/"
         then
            raise O.Invalid_Request with "dependency outside assessment snapshot";
         end if;
         return Ada.Directories.Containing_Directory (Registered) & Path (Path'First + Parent'Length .. Path'Last);
      end Bound_Path;

      function Source_Path (Path : String) return String is
      begin
         if Has_Candidate and then Path = Root then
            return Candidate_Sources.Source_Path (Candidate);
         elsif Has_Candidate and then Path'Length > Root'Length
           and then Path (Path'First .. Path'First + Root'Length - 1) = Root
           and then Path (Path'First + Root'Length) = '/'
         then
            return Candidate_Sources.Source_Path (Candidate) & Path (Path'First + Root'Length .. Path'Last);
         end if;
         return Path;
      end Source_Path;
   begin
      CryptoLib.Hashes.Initialize_SHA256 (Hash);
      Frame (Hash, (if Has_Candidate then "ada-quality-candidate-dependencies-v1"
                    else "ada-quality-assessment-dependencies-v1"));
      for Crate of Roots loop
         declare
            Path : constant String := To_String (Crate);
            Subject : constant String := Source_Path (Path);
            Manifest : constant String := Bounded_Files.Read
              (Subject & "/alire.toml", Resource_Limits.Maximum_File_Bytes);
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
            Frame (Hash, Bound_Path (Path));
            Frame (Hash, Manifest);
            Frame (Hash, Lock);
            Frame (Hash, Checks.Source_Fingerprint (Subject));
         end;
      end loop;
      return Finish (Hash);
   exception
      when O.Invalid_Request => raise;
      when others =>  --  AQ: audited exception boundary
         raise O.Invalid_Request with "required dependency evidence is unavailable";
   end Dependency_Digest;

   function Dependencies
     (Root : String; Candidate : Candidate_Sources.View := Candidate_Sources.No_Candidate) return String
   is (Dependency_Digest (Root, Candidate, ""));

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
      Frame (Hash, Ada.Environment_Variables.Value ("ADA_QUALITY_ANALYSIS_MODE", "local-v1"));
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

   function Candidate_Profile (Value : Policy.Quality_Policy; Source : Candidate_Sources.View) return String is
      Hash : CryptoLib.Hashes.SHA256_Context;
   begin
      if Candidate_Sources.Identity (Source)'Length = 0 then
         raise O.Invalid_Request with "candidate profile requires native producer evidence";
      end if;
      CryptoLib.Hashes.Initialize_SHA256 (Hash);
      Frame (Hash, "ada-quality-candidate-assessment-profile-v4");
      Frame (Hash, Documentation_Profiles.Current'Image);
      Frame (Hash, Profile (Value));
      Frame (Hash, Candidate_Sources.Producer_Fingerprint (Source));
      return Finish (Hash);
   end Candidate_Profile;

   function Snapshot_Matches
     (Request : Assessment_Operations.Assessment_Request; Value : Policy.Quality_Policy;
      Snapshot : Workspaces.Workspace) return Boolean
   is
      Root : constant String := Workspaces.Path (Snapshot);
   begin
      return Request.Scope = O.Registered_Source
        and then Request.Source_Fingerprint = Checks.Source_Fingerprint (Root)
        and then Request.Policy_Fingerprint = Policy.Fingerprint (Value)
        and then Request.Toolchain_Fingerprint = Checks.Current_Toolchain_Fingerprint (Root)
        and then Request.Dependency_Fingerprint =
          Dependency_Digest (Root, Candidate_Sources.No_Candidate, To_String (Request.Project_Path))
        and then Request.Profile_Fingerprint = Profile (Value);
   end Snapshot_Matches;

   function Match
     (Request : O.Assessment_Request; Value : Policy.Quality_Policy;
      Candidate : Candidate_Sources.View := Candidate_Sources.No_Candidate) return Boolean
   is
      Root : constant String := To_String (Request.Project_Path);
   begin
      if Request.Scope = O.Candidate_Source then
         return Request.Project_Path = Candidate_Sources.Registered_Path (Candidate)
           and then Request.Scope_Identity = Candidate_Sources.Identity (Candidate)
           and then Request.Candidate_Manifest = Candidate_Sources.Manifest (Candidate)
           and then Candidate_Sources.Is_Current (Candidate)
           and then Request.Source_Fingerprint = Candidate_Sources.Fingerprint (Candidate)
           and then Request.Policy_Fingerprint = Policy.Fingerprint (Value)
           and then Request.Toolchain_Fingerprint = Checks.Current_Toolchain_Fingerprint (Root)
           and then Request.Dependency_Fingerprint = Dependencies (Root, Candidate)
           and then Request.Profile_Fingerprint = Candidate_Profile (Value, Candidate);
      elsif Candidate_Sources.Identity (Candidate)'Length > 0 then
         return False;
      end if;
      return Request.Source_Fingerprint = Checks.Source_Fingerprint (Root)
        and then Request.Policy_Fingerprint = Policy.Fingerprint (Value)
        and then Request.Toolchain_Fingerprint = Checks.Current_Toolchain_Fingerprint (Root)
        and then Request.Dependency_Fingerprint = Dependencies (Root)
        and then Request.Profile_Fingerprint = Profile (Value);
   end Match;
end Ada_Quality.Operation_Inputs;
