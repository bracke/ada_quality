with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with AUnit.Assertions; use AUnit.Assertions;
with AUnit.Test_Caller;
with AUnit.Test_Fixtures;
with Ada_Quality.Dependency_Inventory;
with Ada_Quality.Temporary_Directories;
with Hostkit.Fs;
with Hostkit.Metadata;
with Project_Tools.Files;

package body Dependency_Inventory_Suite is
   package I renames Ada_Quality.Dependency_Inventory;
   package T renames Ada_Quality.Temporary_Directories;
   package D renames Ada.Directories;
   use type I.Scope;
   use type I.Resolution;
   type Fixture is new AUnit.Test_Fixtures.Test_Fixture with null record;
   package Caller is new AUnit.Test_Caller (Fixture);
   LF : constant Character := ASCII.LF;
   Header : constant String := "[solution]" & LF & "[solution.context]" & LF & "solved = true" & LF;
   Manifest : constant String := "name = ""consumer""" & LF & "version = ""1.0.0""" & LF
     & "[[depends-on]]" & LF & "library = ""*""" & LF;
   State : constant String := "[[solution.state]]" & LF & "crate = ""library""" & LF
     & "transitivity = ""direct""" & LF & "versions = ""*""" & LF;
   Linked : constant String := State & "fulfilment = ""linked""" & LF & "[solution.state.link]" & LF
     & "path = ""../library""" & LF;
   Release : constant String := State & "fulfilment = ""solved""" & LF & "[solution.state.release]" & LF
     & "name = ""library""" & LF & "version = ""1.0.0""" & LF & "[solution.state.release.origin]" & LF
     & "url = ""https://example.invalid/library.tar""" & LF;
   procedure Write (Path, Content : String) renames Project_Tools.Files.Write_Raw_File;

   procedure Reject (Root : String) is
      Result : I.Inventory;
   begin
      Result := I.Inspect (Root, I.Production);
      Assert (False, "accepted invalid evidence for " & To_String (Result.Crate));
   exception
      when I.Unavailable => null;
   end Reject;

   procedure Local (Item : in out Fixture) is
      pragma Unreferenced (Item);
      Temp : T.Temporary_Directory;
      Value : I.Inventory;
   begin
      T.Create (Temp, "dependency-local");
      declare
         Root : constant String := T.Child (Temp, "consumer");
         Lib : constant String := T.Child (Temp, "library");
         Pin : constant String := "[[pins]]" & LF & "library = { path = ""../library"" }" & LF;
      begin
         D.Create_Path (Root & "/alire");
         D.Create_Path (Lib & "/src");
         Write (Root & "/alire.toml", Manifest & Pin);
         Reject (Root);
         Write (Root & "/alire/alire.lock", Header & Linked);
         Write (Lib & "/alire.toml", "name = ""wrong""" & LF & "version = ""1.0.0""" & LF);
         Reject (Root);
         Write (Lib & "/alire.toml", "name = ""library""" & LF & "version = ""1.0.0""" & LF);
         Write (Lib & "/src/body.adb", "first");
         for Context in I.Scope loop
            Value := I.Inspect (Root, Context);
            Assert (I.Current (Value) and then Value.Dependencies.Last_Index = 1
                    and then Value.Dependencies (1).Origin = I.Local_Link
                    and then Value.Dependencies (1).Location = Lib
                    and then Value.Dependencies (1).Kind = Context, "wrong local resolution");
         end loop;
         D.Create_Path (Lib & "/obj");
         Write (Lib & "/obj/generated", "ignored");
         Assert (I.Current (Value), "generated output changed dependency");
         Write (Lib & "/src/body.adb", "other");
         Assert (not I.Current (Value), "mutable link drift missed");
         Write (Lib & "/src/body.adb", "first");
         Assert (I.Current (Value), "source restoration missed");
         declare
            File : constant String := Lib & "/src/body.adb";
            Available : Boolean;
            Mode : constant Natural := Hostkit.Metadata.File_Permission_Bits (File, Available);
         begin
            Assert (Available and then Hostkit.Metadata.Set_Exact_Permissions (File, 8#751#), "mode fixture");
            Assert (not I.Current (Value), "executable bit drift missed");
            Assert (Hostkit.Metadata.Set_Exact_Permissions (File, Mode), "restore source permissions");
         end;
         Write (Root & "/alire.toml", Manifest & "[[pins]]" & LF & "library = { path = "".."" }" & LF);
         Reject (Root);
         Write (Root & "/alire.toml", Manifest & Pin);
         Assert (Hostkit.Fs.Create_Link (Lib & "/src/body.adb", Lib & "/alias"), "fixture alias");
         Assert (not I.Current (Value), "aliased dependency accepted");
         Assert (Hostkit.Fs.Delete_Link (Lib & "/alias"), "remove fixture link");
         Assert (I.Current (Value), "validation changed source");
      end;
   end Local;

   procedure Archives (Item : in out Fixture) is
      pragma Unreferenced (Item);
      Temp : T.Temporary_Directory;
      Value : I.Inventory;
      Hash : constant String := "sha256:" & String'(1 .. 64 => 'a');
      Hashes : constant String := "hashes = [""" & Hash & """]" & LF;
   begin
      T.Create (Temp, "dependency-archive");
      declare
         Root : constant String := T.Path (Temp);
         Lock : constant String := Root & "/alire/alire.lock";
      begin
         D.Create_Path (Root & "/alire");
         Write (Root & "/alire.toml", Manifest);
         Write (Lock, Header & Release & Hashes);
         Value := I.Inspect (Root, I.Build);
         Assert (Value.Dependencies.First_Element.Source_Identity = Hash
                 and then Value.Dependencies.First_Element.Origin = I.Release_Archive, "wrong archive binding");
         Write (Lock, Header & Release & "hashes = [""sha256:bad""]" & LF);
         Reject (Root);
         Write (Lock, Header & Release & Hashes & Release & Hashes);
         Reject (Root);
         Write (Lock, Header & State & "fulfilment = ""unknown""" & LF);
         Reject (Root);
         Write (Lock, Header);
         Reject (Root);
         Write (Lock, "not toml");
         Reject (Root);
         Write (Lock, Header & Release & Hashes);
         Assert (I.Current (Value), "failed validation changed evidence");
      end;
   end Archives;

   function Suite return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := new AUnit.Test_Suites.Test_Suite;
   begin
      Result.Add_Test (Caller.Create ("mutable pin identity, drift and recovery", Local'Access));
      Result.Add_Test (Caller.Create ("solved archives and invalid evidence", Archives'Access));
      return Result;
   end Suite;
end Dependency_Inventory_Suite;
