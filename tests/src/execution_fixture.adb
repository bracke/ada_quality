with Ada.Command_Line;
with Ada.Directories;
with Ada.Text_IO;
with Interfaces.C;
with System;

procedure Execution_Fixture is
   use type Interfaces.C.int;
   function Fork return Interfaces.C.int with Import, Convention => C, External_Name => "fork";
   function Send (Sig : Interfaces.C.int) return Interfaces.C.int
     with Import, Convention => C, External_Name => "raise";
   function Signal (Sig : Interfaces.C.int; Handler : System.Address) return System.Address
     with Import, Convention => C, External_Name => "signal";
   Name : constant String := Ada.Directories.Simple_Name (Ada.Command_Line.Command_Name);
begin
   Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   if Name = "exit 124 fixture" then
      Ada.Command_Line.Set_Exit_Status (124);
   elsif Name = "signal fixture" then
      Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, "stderr-evidence");
      Ada.Text_IO.Flush (Ada.Text_IO.Standard_Error);
      if Send (15) /= 0 then
         raise Program_Error;
      end if;
   elsif Name = "process tree fixture" then
      declare
         --  Inherit SIG_IGN in the child before publishing its PID.
         Previous : constant System.Address := Signal (15, System'To_Address (1));
         Child : constant Interfaces.C.int := Fork;
         File : Ada.Text_IO.File_Type;
      begin
         if Child > 0 then
            declare
               Ignored : constant System.Address := Signal (15, Previous);
               pragma Unreferenced (Ignored);
            begin
               Ada.Text_IO.Create (File, Ada.Text_IO.Out_File, "descendant.pid");
               Ada.Text_IO.Put_Line (File, Child'Image);
               Ada.Text_IO.Close (File);
            end;
         end if;
         if Child >= 0 then
            delay 30.0;
         end if;
      end;
   end if;
end Execution_Fixture;
