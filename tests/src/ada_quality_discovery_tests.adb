with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with AUnit.Assertions; use AUnit.Assertions;
with Ada_Quality.CLI;
with Ada_Quality.CLI_Arguments;
with Ada_Quality.Storage;
with Ada_Quality.Storage.Registry;
with Ada_Quality.Storage.Testing;
with Ada_Quality.Temporary_Directories;
with GNAT.SHA256;
with Project_Tools.Files;

package body Ada_Quality_Discovery_Tests is
   procedure Run is
      package T renames Ada_Quality.Temporary_Directories;
      Temp : T.Temporary_Directory;
      Store : Ada_Quality.Storage.Store;
      Code : Natural;
      Id : Positive;
      Before : Unbounded_String;
      function Invoke (Database_Path, Root : String) return Natural is
        (Ada_Quality.CLI.Run (Ada_Quality.CLI_Arguments.Create
          ([To_Unbounded_String ("project"), To_Unbounded_String ("discover"), To_Unbounded_String (Root),
            To_Unbounded_String ("--database"), To_Unbounded_String (Database_Path),
            To_Unbounded_String ("--format"), To_Unbounded_String ("json"),
            To_Unbounded_String ("--read-only")])));
   begin
      T.Create (Temp, "aq-discovery-readonly");
      declare
         Root : constant String := T.Child (Temp, "portfolio");
         Database_Path : constant String := T.Child (Temp, "registry.db");
         Project : constant String := Root & "/registered";
         New_Project : constant String := Root & "/new-project";
      begin
         Ada.Directories.Create_Directory (Root);
         Ada.Directories.Create_Directory (Project);
         Ada.Directories.Create_Directory (New_Project);
         for Path of Project_Tools.Files.Name_List'
           ([To_Unbounded_String (Project), To_Unbounded_String (New_Project)])
         loop
            Project_Tools.Files.Write_Raw_File
              (To_String (Path) & "/alire.toml", "name = ""discovered""" & ASCII.LF
               & "version = ""0.1.0""" & ASCII.LF);
         end loop;
         Code := Invoke (Database_Path, Root);
         Assert (Code /= 0 and then not Ada.Directories.Exists (Database_Path),
                 "read-only discovery must reject missing registry evidence without creating a database");
         Ada_Quality.Storage.Open (Store, Database_Path);
         Id := Ada_Quality.Storage.Registry.Add_Project (Store, Project);
         Ada_Quality.Storage.Registry.Set_Enabled (Store, Id, False);
         Ada_Quality.Storage.Close (Store);
         Before := To_Unbounded_String (GNAT.SHA256.Digest (Project_Tools.Files.Read_Raw_File (Database_Path)));
         Code := Invoke (Database_Path, Root);
         Assert (Code = 0, "explicit read-only discovery contract must be supported by the qualified producer");
         Assert (GNAT.SHA256.Digest (Project_Tools.Files.Read_Raw_File (Database_Path)) = To_String (Before),
                 "read-only discovery preserves registry identity, project eligibility and unrelated history bytes");
         Code := Ada_Quality.CLI.Run (Ada_Quality.CLI_Arguments.Create
           ([To_Unbounded_String ("project"), To_Unbounded_String ("discover"), To_Unbounded_String (Root),
             To_Unbounded_String ("--database"), To_Unbounded_String (Database_Path),
             To_Unbounded_String ("--read-only"), To_Unbounded_String ("--add")]));
         Assert (Code /= 0, "read-only discovery cannot be combined with registration authority");
         Assert (GNAT.SHA256.Digest (Project_Tools.Files.Read_Raw_File (Database_Path)) = To_String (Before),
                 "conflicting discovery authority refuses before any state mutation");
         Ada_Quality.Storage.Open (Store, Database_Path, Create_If_Missing => False);
         Assert (Natural (Ada_Quality.Storage.Registry.Projects (Store).Length) = 1,
                 "discovery must not register found projects implicitly");
         Assert (not Ada_Quality.Storage.Registry.Project (Store, Id).Enabled,
                 "discovery must not enlarge an owner's disabled-project eligibility");
         Ada_Quality.Storage.Testing.Set_Schema_Version (Store, 7);
         Ada_Quality.Storage.Close (Store);
         Before := To_Unbounded_String (GNAT.SHA256.Digest (Project_Tools.Files.Read_Raw_File (Database_Path)));
         Code := Invoke (Database_Path, Root);
         Assert (Code /= 0, "read-only discovery rejects unsupported registry schemas");
         Assert (GNAT.SHA256.Digest (Project_Tools.Files.Read_Raw_File (Database_Path)) = To_String (Before),
                 "read-only discovery must never migrate an unsupported registry schema");
      end;
      T.Cleanup (Temp);
   end Run;
end Ada_Quality_Discovery_Tests;
