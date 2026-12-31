with Ada.Command_Line;
with Ada_Quality.CLI;
with Hostkit.Signals;

procedure Ada_Quality_CLI is
   --  Application entry point that dispatches the CLI and applies its stable exit status.
   Sigpipe_Status : constant Boolean :=
     Hostkit.Signals.Set_Disposition (Hostkit.Signals.Signal_Pipe, Hostkit.Signals.Disposition_Default);
   pragma Unreferenced (Sigpipe_Status);
   Code : constant Natural := Ada_Quality.CLI.Run;
begin
   Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Exit_Status (Code));
end Ada_Quality_CLI;
