with Ada.Strings.Unbounded;
with Ada.Command_Line; use Ada.Command_Line;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Text_IO; use Ada.Text_IO;
with Ada_Quality_Config;
with Project_Tools.Files;
with Project_Tools.Processes;

procedure Quality_Release is
   package D renames Ada.Directories;
   package P renames Project_Tools.Processes;
   Version : constant String := Ada_Quality_Config.Crate_Version;
   Name : constant String := "ada-quality-" & Version;
   Stage : constant String := "dist/" & Name;
   Archive : constant String := Stage & "-linux-x86_64.tar.gz";
   Binary : constant String := "bin/ada-quality";
   Manual : constant String := "docs/ada-quality.1";
   Prefix : constant String := Ada.Environment_Variables.Value ("DESTDIR", "")
     & Ada.Environment_Variables.Value ("PREFIX", "/usr/local");

   procedure Copy (Source, Target : String; Mode : String := "644") is
   begin
      P.Run ("install " & Target, ".", P.Locate_Command ("install"),
             P.Arguments ([P.Argument ("-Dm" & Mode), P.Argument ("--"), P.Argument (Source), P.Argument (Target)]));
   end Copy;

   procedure Remove (Path : String) is
   begin
      if D.Exists (Path) then
         D.Delete_File (Path);
      end if;
   end Remove;

   procedure Schemas (Target : String; Delete : Boolean := False) is
      procedure Visit (Item : D.Directory_Entry_Type) is
         Path : constant String := Target & "/" & D.Simple_Name (Item);
      begin
         if Delete then
            Remove (Path);
         else
            Copy (D.Full_Name (Item), Path);
         end if;
      end Visit;
   begin
      D.Search ("docs", "*.schema.json", [D.Ordinary_File => True, others => False], Visit'Access);
   end Schemas;

   procedure Install (Delete : Boolean) is
      procedure Completion (Shell, Relative : String) is
         Path : constant String := Prefix & "/share/" & Relative;
         Output : P.Unbounded_String;
      begin
         if Delete then
            Remove (Path);
         else
            P.Run ("completion", ".", "./" & Binary,
                   P.Arguments ([P.Argument ("completion"), P.Argument (Shell)]), Output);
            D.Create_Path (D.Containing_Directory (Path));
            Project_Tools.Files.Write_Raw_File (Path, Ada.Strings.Unbounded.To_String (Output));
         end if;
      end Completion;
      Man : constant String := Prefix & "/share/man/man1/ada-quality.1";
   begin
      if Prefix = "" then
         raise Constraint_Error with "empty installation prefix";
      end if;
      if Delete then
         Remove (Prefix & "/" & Binary);
         Remove (Man);
      else
         Copy (Binary, Prefix & "/" & Binary, "755");
         Copy (Manual, Man);
      end if;
      Schemas (Prefix & "/share/ada-quality/schemas", Delete);
      Completion ("bash", "bash-completion/completions/ada-quality");
      Completion ("zsh", "zsh/site-functions/_ada-quality");
      Completion ("fish", "fish/vendor_completions.d/ada-quality.fish");
   end Install;

   procedure Package_Release is
   begin
      Copy (Binary, Stage & "/" & Binary, "755");
      Copy ("README.md", Stage & "/README.md");
      Copy ("LICENSE", Stage & "/LICENSE");
      Copy ("CHANGELOG.md", Stage & "/CHANGELOG.md");
      Copy (Manual, Stage & "/" & Manual);
      Schemas (Stage & "/docs");
      P.Run ("compress", ".", P.Locate_Command ("tar"),
             P.Arguments ([P.Argument ("-C"), P.Argument ("dist"), P.Argument ("-czf"),
                           P.Argument (Archive), P.Argument (Name)]));
   end Package_Release;
begin
   if Argument_Count /= 1 then
      raise Constraint_Error with "expected install, uninstall, package, clean-package or print-version";
   elsif Argument (1) = "print-version" then
      Put_Line (Version);
   elsif Argument (1) = "install" or else Argument (1) = "uninstall" then
      Install (Argument (1) = "uninstall");
   elsif Argument (1) = "package" then
      Package_Release;
   elsif Argument (1) = "clean-package" then
      Remove (Archive);
      if D.Exists (Stage) then
         D.Delete_Tree (Stage);
      end if;
   else
      raise Constraint_Error with "unknown operation " & Argument (1);
   end if;
exception
   when E : others =>
      Put_Line (Standard_Error, Ada.Exceptions.Exception_Message (E));
      Set_Exit_Status (Failure);
end Quality_Release;
