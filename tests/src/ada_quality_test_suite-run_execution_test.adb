separate (Ada_Quality_Test_Suite)
--  AQ-WAIVER: SRC-03 target=run_execution_test owner=core expires=2027-11-21 justification=one-component-fixture-matrix
procedure Run_Execution_Test is
begin
declare
   Hostile_Root : constant String := Fixture_Root & "/ada quality ; hostile";
   Signal_Path  : constant String := Hostile_Root & "/signal fixture.sh";
   Exit_124_Path : constant String := Hostile_Root & "/exit 124 fixture.sh";
   Process_Tree_Path : constant String := Hostile_Root & "/process tree fixture.sh";
   Descendant_Path : constant String := Hostile_Root & "/descendant.pid";
   Loud_Text : constant String := "0123456789warning: late diagnostic";
   Slow : constant Ada_Quality.Execution.Run_Result :=
     Ada_Quality.Execution.Run
       (Directory => Ada.Directories.Current_Directory,
        Program => "sleep",
        Arguments => Project_Tools.Processes.Arguments
          ([Project_Tools.Processes.Argument ("2")]),
        Timeout_Seconds => 1,
        Maximum_Bytes => 128);
   Loud : constant Ada_Quality.Execution.Run_Result :=
     Ada_Quality.Execution.Run
       (Directory => Ada.Directories.Current_Directory,
        Program => "printf",
        Arguments => Project_Tools.Processes.Arguments
          ([Project_Tools.Processes.Argument (Loud_Text)]),
        Timeout_Seconds => 2,
        Maximum_Bytes => 5);
   Flood : constant Ada_Quality.Execution.Run_Result :=
     Ada_Quality.Execution.Run
       (Directory => Ada.Directories.Current_Directory,
        Program => "seq",
        Arguments => Project_Tools.Processes.Arguments
          ([Project_Tools.Processes.Argument ("1"), Project_Tools.Processes.Argument ("5000")]),
        Timeout_Seconds => 2,
        Maximum_Bytes => 5);
   Burst_Text : constant String := String'(1 .. 65_536 => 'x') & "end-of-native-candidate";
   Burst : constant Ada_Quality.Execution.Run_Result :=
     Ada_Quality.Execution.Run
       (Directory => Ada.Directories.Current_Directory, Program => "printf",
        Arguments => Project_Tools.Processes.Arguments
          ([Project_Tools.Processes.Argument ("%s"), Project_Tools.Processes.Argument (Burst_Text)]),
        Timeout_Seconds => 2, Maximum_Bytes => Burst_Text'Length);
   Bounded_Burst : constant Ada_Quality.Execution.Run_Result :=
     Ada_Quality.Execution.Run
       (Directory => Ada.Directories.Current_Directory, Program => "printf",
        Arguments => Project_Tools.Processes.Arguments
          ([Project_Tools.Processes.Argument ("%s"), Project_Tools.Processes.Argument (Burst_Text)]),
        Timeout_Seconds => 2, Maximum_Bytes => 5);
   Missing : constant Ada_Quality.Execution.Run_Result :=
     Ada_Quality.Execution.Run
       (Directory => Ada.Directories.Current_Directory,
        Program => "ada-quality-command-that-does-not-exist",
        Arguments => Project_Tools.Processes.No_Arguments,
        Timeout_Seconds => 1,
        Maximum_Bytes => 32);
   Escaped_Missing : constant Ada_Quality.Execution.Run_Result :=
     Ada_Quality.Execution.Run
       (Directory => Ada.Directories.Current_Directory,
        Program => "missing'\" & ASCII.LF & ASCII.CR & ASCII.HT,
        Arguments => Project_Tools.Processes.No_Arguments,
        Timeout_Seconds => 1,
        Maximum_Bytes => 32);
   Short_Option : constant Ada_Quality.Execution.Run_Result :=
     Ada_Quality.Execution.Run
       (Directory => Ada.Directories.Current_Directory,
        Program => "true",
        Arguments => Project_Tools.Processes.Arguments
          ([Project_Tools.Processes.Argument ("-abc")]),
        Timeout_Seconds => 1,
        Maximum_Bytes => 32);
   Tail_A : constant Ada_Quality.Execution.Run_Result :=
     Ada_Quality.Execution.Run
       (Directory => Ada.Directories.Current_Directory, Program => "printf",
        Arguments => Project_Tools.Processes.Arguments
          ([Project_Tools.Processes.Argument ("same-prefix-A")]),
        Timeout_Seconds => 2, Maximum_Bytes => 5);
   Tail_B : constant Ada_Quality.Execution.Run_Result :=
     Ada_Quality.Execution.Run
       (Directory => Ada.Directories.Current_Directory, Program => "printf",
        Arguments => Project_Tools.Processes.Arguments
          ([Project_Tools.Processes.Argument ("same-prefix-B")]),
        Timeout_Seconds => 2, Maximum_Bytes => 5);
begin
   Project_Tools.Files.Delete_Tree (Hostile_Root);
   Ada.Directories.Create_Path (Hostile_Root);
   Project_Tools.Files.Write_Text_File
     (Signal_Path,
      "#!/bin/sh" & ASCII.LF & "printf 'stderr-evidence\n' >&2" & ASCII.LF &
      "kill -TERM $$" & ASCII.LF);
   Project_Tools.Files.Write_Text_File
     (Exit_124_Path, "#!/bin/sh" & ASCII.LF & "exit 124" & ASCII.LF);
   Project_Tools.Files.Write_Text_File
     (Process_Tree_Path,
      "#!/bin/sh" & ASCII.LF &
      "(trap '' TERM; exec sleep 30) &" & ASCII.LF &
      "child=$!" & ASCII.LF &
      "printf '%s\n' ""$child"" > descendant.pid" & ASCII.LF &
      "wait ""$child""" & ASCII.LF);
   declare
      Chmod : constant Ada_Quality.Execution.Run_Result :=
        Ada_Quality.Execution.Run
          (Hostile_Root, "chmod",
           Project_Tools.Processes.Arguments
             ([Project_Tools.Processes.Argument ("+x"),
               Project_Tools.Processes.Argument (Signal_Path),
               Project_Tools.Processes.Argument (Exit_124_Path),
               Project_Tools.Processes.Argument (Process_Tree_Path)]), 2, 128);
      Hostile_Argument : constant String := "$(touch " & Fixture_Root & "/injected) ; literal";
      Literal : constant Ada_Quality.Execution.Run_Result :=
        Ada_Quality.Execution.Run
          (Hostile_Root, "printf",
           Project_Tools.Processes.Arguments
             ([Project_Tools.Processes.Argument (Hostile_Argument)]), 2, 256);
      Signalled : constant Ada_Quality.Execution.Run_Result :=
        Ada_Quality.Execution.Run
          (Hostile_Root, Signal_Path, Project_Tools.Processes.No_Arguments, 2, 256);
      Exit_124 : constant Ada_Quality.Execution.Run_Result :=
        Ada_Quality.Execution.Run
          (Hostile_Root, Exit_124_Path, Project_Tools.Processes.No_Arguments, 2, 256);
      Process_Tree : constant Ada_Quality.Execution.Run_Result :=
        Ada_Quality.Execution.Run
          (Hostile_Root, Process_Tree_Path, Project_Tools.Processes.No_Arguments, 1, 256);
   begin
      Assert (Chmod.Status = Ada_Quality.Execution.Completed and then Chmod.Exit_Code = 0,
        "hostile-path signal fixture is executable");
      Assert (Literal.Status = Ada_Quality.Execution.Completed and then
        To_String (Literal.Output) = Hostile_Argument and then
        not Project_Tools.Files.Exists (Fixture_Root & "/injected"),
        "arguments and hostile working-directory characters are never shell-interpolated");
      Assert
        (Ada.Strings.Fixed.Index (To_String (Literal.Command), Hostile_Argument) = 0 and then
         Ada.Strings.Fixed.Index (To_String (Literal.Command), "<arg>") > 0 and then
         Ada.Strings.Fixed.Index (To_String (Literal.Command), [ASCII.LF]) = 0,
         "auditable command evidence preserves argument shape without sensitive values");
      Assert (Ada.Directories.Current_Directory /= Hostile_Root,
        "child working directories never change the parent process directory");
      Assert (Signalled.Status = Ada_Quality.Execution.Completed and then
        Signalled.Exit_Code /= 0 and then
        Ada.Strings.Fixed.Index (To_String (Signalled.Output), "stderr-evidence") > 0,
        "signal termination is non-passing and stderr is captured as bounded evidence");
      Assert (Exit_124.Status = Ada_Quality.Execution.Completed and then Exit_124.Exit_Code = 124,
        "a child exit code of 124 is not mistaken for a monitor timeout");
      Assert (Process_Tree.Status = Ada_Quality.Execution.Timed_Out,
        "a process-tree deadline is reported as a timeout");
      declare
         Descendant : constant String := Ada.Strings.Fixed.Trim
           (Project_Tools.Files.Read_Raw_File (Descendant_Path), Ada.Strings.Both);
         Probe : Ada_Quality.Execution.Run_Result;
      begin
         delay 0.2;
         Probe := Ada_Quality.Execution.Run
           (Hostile_Root, "kill",
            Project_Tools.Processes.Arguments
              ([Project_Tools.Processes.Argument ("-0"),
                Project_Tools.Processes.Argument (Descendant)]), 2, 256);
         Assert (Probe.Status = Ada_Quality.Execution.Completed and then Probe.Exit_Code /= 0,
           "timeout cleanup terminates TERM-resistant descendants");
      end;
   end;
   Assert (Slow.Status = Ada_Quality.Execution.Timed_Out, "process timeout is enforced");
   Assert (Loud.Status = Ada_Quality.Execution.Completed and then Loud.Truncated,
     "captured process output is bounded");
   Assert (Length (Loud.Output) = 5, "bounded output has the configured maximum length");
   Assert
     (Loud.Output_Bytes = Long_Long_Integer (Loud_Text'Length) and then
      Long_Long_Integer (Length (Loud.Output)) < Loud.Output_Bytes,
      "complete output byte counts survive retained-text truncation");
   Assert
     (Tail_A.Truncated and then Tail_B.Truncated and then Tail_A.Output = Tail_B.Output and then
      Tail_A.Output_Digest /= Tail_B.Output_Digest and then
      Tail_A.Output_Bytes = 13 and then Tail_B.Output_Bytes = 13,
      "complete-output digests distinguish equal retained prefixes with different tails");
   declare
      Incomplete_Diagnostics : constant Indicator_Result :=
        Ada_Quality.Checks.Inspected_Output_Result
          (DOC_02, Loud,
           Ada.Strings.Fixed.Index
             (Ada.Characters.Handling.To_Lower (To_String (Loud.Output)), "warning:") = 0,
           "documentation has no warnings", "documentation contains warnings");
   begin
      Assert
        (Incomplete_Diagnostics.Execution = Blocked and then
         Incomplete_Diagnostics.Compliance = Unknown,
         "a diagnostic warning beyond the capture limit cannot produce a passing DOC-02 result");
      Assert
        (Ada_Quality.Checks.Documentation_Warning_Count
           ("warning: output directory already exists") = 0 and then
         Ada_Quality.Checks.Documentation_Warning_Count
           ("sample.ads:2:14: warning: entity Undocumented is not documented") = 1,
         "DOC-01 classifies undocumented-entity diagnostics independently of other GNATdoc warnings");
      Assert
        (Ada_Quality.Checks.Documentation_Warning_Count
           ("sample.ads:2:14: warning: entity Undocumented is not documented" & ASCII.LF &
            "sample.ads:2:14: warning: entity Undocumented is not documented") = 1,
         "DOC-01 counts repeated GNATdoc diagnostics once");
   end;
   declare
      Doc_Root : constant String := Hostile_Root & "/doc_project";
      Owned    : Ada.Strings.Unbounded.Unbounded_String;
   begin
      Ada.Directories.Create_Path (Doc_Root & "/src");
      Ada.Directories.Create_Path (Doc_Root & "/tests/src");
      Project_Tools.Files.Write_Text_File (Doc_Root & "/src/demo.ads", "package Demo is end Demo;" & ASCII.LF);
      Project_Tools.Files.Write_Text_File
        (Doc_Root & "/src/demo-internal.ads",
         "--  private package in a comment is inert" & ASCII.LF &
         "pragma Ada_2022;" & ASCII.LF & "with Ada.Text_IO;" & ASCII.LF &
         "private package Demo.Internal is end Demo.Internal;" & ASCII.LF);
      Project_Tools.Files.Write_Text_File
        (Doc_Root & "/src/demo-internal-parts.ads",
         "package Demo.Internal.Parts is end Demo.Internal.Parts;" & ASCII.LF);
      Project_Tools.Files.Write_Text_File
        (Doc_Root & "/src/demo-api.ads",
         "limited private with Demo.Internal;" & ASCII.LF & "private with Demo.Internal.Parts;" & ASCII.LF &
         "package Demo.API is end Demo.API;" & ASCII.LF);
      Project_Tools.Files.Write_Text_File
        (Doc_Root & "/tests/src/demo_tests.ads", "package Demo_Tests is end;" & ASCII.LF);
      Owned := Ada.Strings.Unbounded.To_Unbounded_String (Ada_Quality.Checks.Public_Specifications (Doc_Root));
      Assert (To_String (Owned) = ASCII.LF & "demo-api.ads" & ASCII.LF & "demo.ads" & ASCII.LF or else
        To_String (Owned) = ASCII.LF & "demo.ads" & ASCII.LF & "demo-api.ads" & ASCII.LF,
        "DOC-01 audits public specs only, not private units, their children or tests: " & To_String (Owned));
      Assert
        (Ada_Quality.Checks.Documentation_Warning_Count
           ("demo.ads:1:9: warning: entity Demo is not documented" & ASCII.LF &
            "demo-internal.ads:4:17: warning: entity Demo.Internal is not documented" & ASCII.LF &
            "giflib-animations.ads:3:9: warning: entity Giflib.Animations is not documented", To_String (Owned)) = 1,
         "DOC-01 counts only the assessed project's public specifications, not dependencies");
      Assert
        (not Ada_Quality.Checks.Has_Documentation_Warning
           ("giflib-animations.ads:3:9: warning: entity Giflib.Animations is not documented" & ASCII.LF &
            "demo-internal-parts.ads:1:9: warning: entity Parts is not documented", To_String (Owned)) and then
         Ada_Quality.Checks.Has_Documentation_Warning
           ("demo-api.ads:3:9: warning: entity Demo.API is not documented", To_String (Owned)) and then
         Ada_Quality.Checks.Has_Documentation_Warning ("warning: output directory exists", To_String (Owned)),
         "DOC-02 ignores dependency and private-unit warnings but keeps the project's and generation warnings");
   end;
   Assert (Flood.Status = Ada_Quality.Execution.Completed and then Flood.Truncated,
     "output larger than the internal process buffer completes with bounded capture");
   Assert (Length (Flood.Output) = 5, "large streamed output retains only the configured byte limit");
   Assert
     (Burst.Status = Ada_Quality.Execution.Completed and then Burst.Exit_Code = 0 and then
      not Burst.Truncated and then To_String (Burst.Output) = Burst_Text and then
      Burst.Output_Bytes = Long_Long_Integer (Burst_Text'Length),
      "a fast process larger than the internal buffer retains every output byte and its final suffix");
   Assert
     (Bounded_Burst.Status = Ada_Quality.Execution.Completed and then Bounded_Burst.Exit_Code = 0 and then
      Bounded_Burst.Truncated and then To_String (Bounded_Burst.Output) = Burst_Text (1 .. 5) and then
      Bounded_Burst.Output_Bytes = Burst.Output_Bytes and then Bounded_Burst.Output_Digest = Burst.Output_Digest,
      "bounded capture counts and hashes the complete fast output independently of retained text");
   Assert (Missing.Status = Ada_Quality.Execution.Spawn_Error, "missing executable is a spawn error");
   Assert
     (Escaped_Missing.Status = Ada_Quality.Execution.Spawn_Error and then
      Ada.Strings.Fixed.Index (To_String (Escaped_Missing.Command), "\'") > 0 and then
      Ada.Strings.Fixed.Index (To_String (Escaped_Missing.Command), "\\") > 0 and then
      Ada.Strings.Fixed.Index (To_String (Escaped_Missing.Command), "\n") > 0 and then
      Ada.Strings.Fixed.Index (To_String (Escaped_Missing.Command), "\r") > 0 and then
      Ada.Strings.Fixed.Index (To_String (Escaped_Missing.Command), "\t") > 0,
      "auditable command images escape control and quoting characters");
   Assert
     (Short_Option.Status = Ada_Quality.Execution.Completed and then Short_Option.Exit_Code = 0 and then
      Ada.Strings.Fixed.Index (To_String (Short_Option.Command), "-a<value>") > 0,
      "auditable command images retain short-option shape without values");
   declare
      type Concurrent_Results is array (Positive range 1 .. 2) of Ada_Quality.Execution.Run_Result;
      Results : Concurrent_Results;
   begin
      declare
         task type Runner (Index : Positive);
         task body Runner is
            Text : constant String := (if Index = 1 then "first-output" else "second-output");
         begin
            Results (Index) := Ada_Quality.Execution.Run
              (Directory => Ada.Directories.Current_Directory,
               Program => "printf",
               Arguments => Project_Tools.Processes.Arguments
                 ([Project_Tools.Processes.Argument (Text)]),
               Timeout_Seconds => 2,
               Maximum_Bytes => 128);
         end Runner;
         First  : Runner (1);
         Second : Runner (2);
      begin
         null;
      end;
      Assert
        (To_String (Results (1).Output) = "first-output" and then
         To_String (Results (2).Output) = "second-output",
         "concurrent callers are serialized and retain independent capture state");
   end;
   Ada.Environment_Variables.Set ("ADA_QUALITY_TEST_SECRET", "must-not-reach-child");
   declare
      Child_Environment : constant Ada_Quality.Execution.Run_Result :=
        Ada_Quality.Execution.Run
          (Directory => Ada.Directories.Current_Directory, Program => "env",
           Arguments => Project_Tools.Processes.No_Arguments,
           Timeout_Seconds => 2, Maximum_Bytes => 4_096);
   begin
      Ada.Environment_Variables.Clear ("ADA_QUALITY_TEST_SECRET");
      Assert (Child_Environment.Status = Ada_Quality.Execution.Completed,
        "allowlisted child environment can execute");
      Assert
        (Ada.Strings.Fixed.Index (To_String (Child_Environment.Output), "ADA_QUALITY_TEST_SECRET") = 0,
         "non-allowlisted environment variables do not reach child tools");
   exception
      when others =>  --  AQ: audited exception boundary
         Ada.Environment_Variables.Clear ("ADA_QUALITY_TEST_SECRET");
         raise;
   end;
   declare
      Home_Root          : constant String := Hostile_Root & "/home";
      Settings_Directory : constant String := Home_Root & "/.config/alire";
      Data_Directory     : constant String := Home_Root & "/.local/share/alire";
      Had_Home           : constant Boolean := Ada.Environment_Variables.Exists ("HOME");
      Saved_Home         : constant String :=
        (if Had_Home then Ada.Environment_Variables.Value ("HOME") else "");
      Had_Settings       : constant Boolean :=
        Ada.Environment_Variables.Exists ("ALIRE_SETTINGS_DIR");
      Saved_Settings     : constant String :=
        (if Had_Settings then Ada.Environment_Variables.Value ("ALIRE_SETTINGS_DIR") else "");
      Had_Config         : constant Boolean :=
        Ada.Environment_Variables.Exists ("XDG_CONFIG_HOME");
      Saved_Config       : constant String :=
        (if Had_Config then Ada.Environment_Variables.Value ("XDG_CONFIG_HOME") else "");
      Had_Data           : constant Boolean :=
        Ada.Environment_Variables.Exists ("XDG_DATA_HOME");
      Saved_Data         : constant String :=
        (if Had_Data then Ada.Environment_Variables.Value ("XDG_DATA_HOME") else "");

      procedure Restore_Environment is
      begin
         if Had_Home then
            Ada.Environment_Variables.Set ("HOME", Saved_Home);
         else
            Ada.Environment_Variables.Clear ("HOME");
         end if;
         if Had_Settings then
            Ada.Environment_Variables.Set ("ALIRE_SETTINGS_DIR", Saved_Settings);
         else
            Ada.Environment_Variables.Clear ("ALIRE_SETTINGS_DIR");
         end if;
         if Had_Config then
            Ada.Environment_Variables.Set ("XDG_CONFIG_HOME", Saved_Config);
         else
            Ada.Environment_Variables.Clear ("XDG_CONFIG_HOME");
         end if;
         if Had_Data then
            Ada.Environment_Variables.Set ("XDG_DATA_HOME", Saved_Data);
         else
            Ada.Environment_Variables.Clear ("XDG_DATA_HOME");
         end if;
      end Restore_Environment;
   begin
      Ada.Directories.Create_Path (Settings_Directory);
      Ada.Directories.Create_Path (Data_Directory);
      Ada.Environment_Variables.Set ("HOME", Home_Root);
      Ada.Environment_Variables.Clear ("ALIRE_SETTINGS_DIR");
      Ada.Environment_Variables.Clear ("XDG_CONFIG_HOME");
      Ada.Environment_Variables.Clear ("XDG_DATA_HOME");
      declare
         Child_Environment : constant Ada_Quality.Execution.Run_Result :=
           Ada_Quality.Execution.Run
             (Directory => Ada.Directories.Current_Directory, Program => "env",
              Arguments => Project_Tools.Processes.No_Arguments,
              Timeout_Seconds => 2, Maximum_Bytes => 4_096);
      begin
         Restore_Environment;
         Assert
           (Ada.Strings.Fixed.Index
              (To_String (Child_Environment.Output),
               "XDG_CONFIG_HOME=" & Home_Root & "/.config") > 0 and then
            Ada.Strings.Fixed.Index
              (To_String (Child_Environment.Output),
               "XDG_DATA_HOME=" & Home_Root & "/.local/share") > 0,
            "conventional user config and data directories reach the clean environment");
      end;
   exception
      when others =>  --  AQ: audited exception boundary
         Restore_Environment;
         raise;
   end;
   Project_Tools.Files.Write_Text_File
     (Hostile_Root & "/warning_fixture.adb",
      "with Ada.Text_IO;" & ASCII.LF &
      "procedure Warning_Fixture is" & ASCII.LF &
      "begin" & ASCII.LF & "   null;" & ASCII.LF &
      "end Warning_Fixture;" & ASCII.LF);
   Project_Tools.Files.Write_Text_File
     (Hostile_Root & "/warning_fixture.gpr",
      "project Warning_Fixture is" & ASCII.LF &
      "   for Source_Dirs use (""."");" & ASCII.LF &
      "   for Object_Dir use ""warning-obj"";" & ASCII.LF &
      "   for Main use (""warning_fixture.adb"");" & ASCII.LF &
      "   package Compiler is" & ASCII.LF &
      "      for Switches (""warning_fixture.adb"") use " &
      "(""-gnat2022"", ""-gnatwA"", ""-gnatVa"");" & ASCII.LF &
      "      for Trailing_Required_Switches (""Ada"") use (""-gnato"");" & ASCII.LF &
      "   end Compiler;" & ASCII.LF &
      "end Warning_Fixture;" & ASCII.LF);
   Project_Tools.Files.Write_Text_File
     (Hostile_Root & "/ada_quality_warning_gate_1.gpr",
      Ada_Quality.Checks.Warning_Gate_Project
        (Ada.Directories.Full_Name (Hostile_Root & "/warning_fixture.gpr"), 1));
   declare
      function Diagnostic (Text : String; Suite : Boolean := True) return String
        renames Ada_Quality.Execution.Failure_Diagnostic;
      Failure : constant String := "engine.adb:15:26: error: invalid register";
      Noise : constant String (1 .. 300) := [others => 'x'];
      Marker : constant String := ASCII.LF & "[diagnostic truncated]";
   begin
      Assert (Diagnostic (Noise & ASCII.LF & Failure, False) = Failure & Marker and then
        Diagnostic (Noise & ASCII.LF & "gprbuild: failed", False) = "gprbuild: failed" & Marker and then
        Diagnostic (Noise & Failure, False)'Length <= 256 + Marker'Length,
        "retain bounded compiler diagnostics beyond the successful build prefix");
      Assert (Diagnostic ("short") = "short" and then
        Diagnostic (Noise & ASCII.LF & "FAIL case") = "FAIL case" & Marker and then
        Diagnostic (Noise & ASCII.LF & "ERROR case") = "ERROR case" & Marker and then
        Diagnostic (Noise & "FAIL case") = Noise (1 .. 256) & Marker and then
        Diagnostic (Noise & ASCII.LF & "FAIL case", False) = Noise (1 .. 256) & Marker,
        "prefer the first AUnit failure line only for suite diagnostics and preserve the byte bound");
   end;
   declare
      Warning_Build : constant Ada_Quality.Execution.Run_Result :=
        Ada_Quality.Execution.Run
          (Hostile_Root, "gprbuild",
           Project_Tools.Processes.Arguments
             ([Project_Tools.Processes.Argument ("-P"),
               Project_Tools.Processes.Argument ("ada_quality_warning_gate_1.gpr"),
               Project_Tools.Processes.Argument ("-j4"),
               Project_Tools.Processes.Argument ("-f"),
               Project_Tools.Processes.Argument ("-p"),
               Project_Tools.Processes.Argument ("-v")]),
           Timeout_Seconds => 20, Maximum_Bytes => 4_096);
      Warning_Output : constant String :=
        Ada.Characters.Handling.To_Lower (To_String (Warning_Build.Output));
   begin
      Assert (Warning_Build.Status = Ada_Quality.Execution.Completed and then
        Warning_Build.Exit_Code /= 0 and then
        Ada.Strings.Fixed.Index (Warning_Output, "-gnatva") > 0 and then
        Ada.Strings.Fixed.Index (Warning_Output, "-gnato") > 0 and then
        Ada.Strings.Fixed.Index (Warning_Output, "ada.text_io") > 0 and then
        Ada.Strings.Fixed.Index (Warning_Output, "not referenced") > 0,
        "BLD-03 wrapper rejects the target warning while extending inherited switches" &
        ASCII.LF & To_String (Warning_Build.Output));
   end;
   --  A library project can only be extended by a project that gives its own Library_Dir.
   Ada.Directories.Create_Directory (Hostile_Root & "/warning_library");
   Project_Tools.Files.Write_Text_File
     (Hostile_Root & "/warning_library/warning_library_unit.ads",
      "package Warning_Library_Unit is" & ASCII.LF &
      "   function Value return Integer;" & ASCII.LF &
      "end Warning_Library_Unit;" & ASCII.LF);
   Project_Tools.Files.Write_Text_File
     (Hostile_Root & "/warning_library/warning_library_unit.adb",
      "package body Warning_Library_Unit is" & ASCII.LF &
      "   function Value return Integer is (1);" & ASCII.LF &
      "end Warning_Library_Unit;" & ASCII.LF);
   Project_Tools.Files.Write_Text_File
     (Hostile_Root & "/warning_library/warning_library.gpr",
      "library project Warning_Library is" & ASCII.LF &
      "   for Source_Dirs use (""."");" & ASCII.LF &
      "   for Object_Dir use ""library-obj"";" & ASCII.LF &
      "   for Library_Name use ""Warning_Library"";  --  Library_Kind stays static" & ASCII.LF &
      "   for Library_Dir use ""library-lib"";" & ASCII.LF &
      "end Warning_Library;" & ASCII.LF);
   Project_Tools.Files.Write_Text_File
     (Hostile_Root & "/warning_library/ada_quality_warning_gate_1.gpr",
      Ada_Quality.Checks.Warning_Gate_Project
        (Ada.Directories.Full_Name (Hostile_Root & "/warning_library/warning_library.gpr"), 1));
   declare
      function Library_Build return Ada_Quality.Execution.Run_Result is
        (Ada_Quality.Execution.Run
           (Hostile_Root & "/warning_library", "gprbuild",
            Project_Tools.Processes.Arguments
              ([Project_Tools.Processes.Argument ("-P"),
                Project_Tools.Processes.Argument ("ada_quality_warning_gate_1.gpr"),
                Project_Tools.Processes.Argument ("-j4"),
                Project_Tools.Processes.Argument ("-f"),
                Project_Tools.Processes.Argument ("-p")]),
            Timeout_Seconds => 20, Maximum_Bytes => 4_096));
      Clean : constant Ada_Quality.Execution.Run_Result := Library_Build;
   begin
      Assert (Clean.Status = Ada_Quality.Execution.Completed and then Clean.Exit_Code = 0,
        "BLD-03 wrapper builds a warning-free library project" & ASCII.LF & To_String (Clean.Output));
      Project_Tools.Files.Write_Text_File
        (Hostile_Root & "/warning_library/warning_library_unit.adb",
         "with Ada.Text_IO;" & ASCII.LF &
         "package body Warning_Library_Unit is" & ASCII.LF &
         "   function Value return Integer is (1);" & ASCII.LF &
         "end Warning_Library_Unit;" & ASCII.LF);
      declare
         Warned : constant Ada_Quality.Execution.Run_Result := Library_Build;
      begin
         Assert (Warned.Status = Ada_Quality.Execution.Completed and then Warned.Exit_Code /= 0 and then
           Ada.Strings.Fixed.Index
             (Ada.Characters.Handling.To_Lower (To_String (Warned.Output)), "not referenced") > 0,
           "BLD-03 wrapper rejects a warning in a library project" & ASCII.LF & To_String (Warned.Output));
      end;
   end;
   --  The stage can contain a project directory with the same name as
   --  the executable. The warning build must leave that directory intact.
   Ada.Directories.Create_Directory (Hostile_Root & "/warning_fixture");
   Project_Tools.Files.Write_Text_File
     (Hostile_Root & "/warning_fixture.adb",
      "procedure Warning_Fixture is" & ASCII.LF &
      "begin" & ASCII.LF & "   null;" & ASCII.LF &
      "end Warning_Fixture;" & ASCII.LF);
   declare
      use type Ada.Directories.File_Kind;
      Build : constant Ada_Quality.Execution.Run_Result :=
        Ada_Quality.Execution.Run
          (Hostile_Root, "gprbuild",
           Project_Tools.Processes.Arguments
             ([Project_Tools.Processes.Argument ("-P"),
               Project_Tools.Processes.Argument ("ada_quality_warning_gate_1.gpr"),
               Project_Tools.Processes.Argument ("-p")]),
           Timeout_Seconds => 20, Maximum_Bytes => 4_096);
   begin
      Assert (Build.Status = Ada_Quality.Execution.Completed and then Build.Exit_Code = 0 and then
        Ada.Directories.Exists (Hostile_Root & "/Ada_Quality_Warning_Gate_1-bin/warning_fixture") and then
        Ada.Directories.Kind (Hostile_Root & "/warning_fixture") = Ada.Directories.Directory,
        "warning build isolates executable from project directory" & ASCII.LF & To_String (Build.Output));
   end;
   Project_Tools.Files.Delete_Tree (Hostile_Root);
end;
end Run_Execution_Test;
