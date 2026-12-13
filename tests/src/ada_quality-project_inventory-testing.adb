with AUnit.Assertions; use AUnit.Assertions;
with Ada.Directories;
with Ada_Quality.Checks;
with Ada_Quality.Temporary_Directories;
with Project_Tools.Files;
package body Ada_Quality.Project_Inventory.Testing is
   procedure Check is
      Temp : Ada_Quality.Temporary_Directories.Temporary_Directory;
   begin
      Ada_Quality.Temporary_Directories.Create (Temp, "native-source-identity");
      declare
         Root : constant String := Ada_Quality.Temporary_Directories.Path (Temp);
         Native : constant String := Root & "/.model_runner";
      begin
         Ada.Directories.Create_Path (Root & "/src");
         Project_Tools.Files.Write_Text_File (Root & "/src/probe.ads", "package Probe is end Probe;");
         declare
            Before : constant String := Ada_Quality.Checks.Source_Fingerprint (Root);
         begin
            Ada.Directories.Create_Path (Native & "/runtime/candidates/fixture/tree/src");
            Project_Tools.Files.Write_Text_File (Native & "/runtime/event.rec", "native execution started");
            Project_Tools.Files.Write_Text_File
              (Native & "/runtime/candidates/fixture/tree/src/probe.ads", "a different workspace source");
            Assert (Ada_Quality.Checks.Source_Fingerprint (Root) = Before,
                    "native task records and workspace source changed registered source identity");
            Project_Tools.Files.Write_Text_File (Native & "/runtime/event.rec", "native execution completed");
            Assert (Ada_Quality.Checks.Source_Fingerprint (Root) = Before,
                    "native lifecycle progress changed registered source identity");
            Assert (Is_Excluded_Source_Directory (".model_runner") and then
                    Is_Excluded_Staging_Directory (".model_runner"),
                    "native runtime state entered source traversal or assessment staging");
            Ada.Directories.Create_Path (Root & "/.authored");
            Project_Tools.Files.Write_Text_File (Root & "/.authored/policy.ads", "authored hidden source");
            Assert (Ada_Quality.Checks.Source_Fingerprint (Root) /= Before,
                    "other hidden authored inputs were excluded with native runtime state");
            Project_Tools.Files.Delete_Tree (Root & "/.authored");
            Project_Tools.Files.Write_Text_File
              (Root & "/src/probe.ads", "package Probe is Answer : Integer; end Probe;");
            Assert (Ada_Quality.Checks.Source_Fingerprint (Root) /= Before,
                    "an authored source edit did not change registered source identity");
         end;
      end;
   end Check;
end Ada_Quality.Project_Inventory.Testing;
