with Ada.IO_Exceptions;
with Ada_Quality.Assessment_Operations;
with Ada_Quality.Bounded_Files;
with Ada_Quality.Operation_Execution;
with Ada_Quality.Operation_Protocol;
with Ada_Quality.Policy;
with Ada_Quality.Storage.Integrity;
with Ada_Quality.Storage.Operations;

separate (Ada_Quality.CLI)
function Run_Operation
  (DB_Path, Policy_Path : String; Subcommand : Subcommand_Id) return Natural
is
   package O renames Ada_Quality.Assessment_Operations;
   package P renames Ada_Quality.Operation_Protocol;
   package S renames Ada_Quality.Storage.Operations;
   package E renames Ada_Quality.Operation_Execution;
   use type O.Assessment_Scope;
   use type O.Operation_State;
   use type P.Action;
   Command : P.Action := P.Status;
   Raw_Command : constant String := Positional (2);
   Item : Ada_Quality.Storage.Store;
   Operation : O.Operation_Id;
   Worker : O.Worker_Id;
   Request : O.Assessment_Request;
   Result : S.Snapshot;
   Missing_Operation : exception;

   function Action_For return P.Action is
   begin
      case Subcommand is
         when Ada_Quality.CLI_Metadata.Operation_Capabilities => return P.Capabilities;
         when Ada_Quality.CLI_Metadata.Operation_Request => return P.Request_Bind;
         when Ada_Quality.CLI_Metadata.Operation_Start => return P.Start;
         when Ada_Quality.CLI_Metadata.Operation_Status => return P.Status;
         when Ada_Quality.CLI_Metadata.Operation_Recover => return P.Recover;
         when Ada_Quality.CLI_Metadata.Operation_Cancel => return P.Cancel;
         when others => raise P.Unsupported_Contract with "unknown or missing assessment operation command";
      end case;
   end Action_For;

   function Failure (Code, Message : String; Exit_Code : Natural) return Natural is
      Bounded_Command : constant String := (if Raw_Command'Length <= 128 then Raw_Command else "invalid");
      Bounded_Message : constant String :=
        (if Message'Length in 1 .. 1_024 then Message else "assessment operation failed; diagnostic exceeds its bound");
   begin
      Ada.Text_IO.Put_Line (Ada.Text_IO.Current_Error, P.Render_Error (Bounded_Command, Code, Bounded_Message));
      return Exit_Code;
   end Failure;

   function Selected_Policy return Ada_Quality.Policy.Quality_Policy is
      Profile : constant String := Option ("--profile", "");
   begin
      if Profile /= "" and then not Ada_Quality.Policy.Is_Profile_Name (Profile) then
         raise Usage_Error with "invalid policy profile name";
      end if;
      declare
         Loaded : constant Ada_Quality.Policy.Load_Result := Ada_Quality.Policy.Load
           (Ada_Quality.Policy.Profile_Path (Policy_Path, Profile));
      begin
         if not Loaded.Success then raise Usage_Error with To_String (Loaded.Error); end if;
         return Loaded.Value;
      end;
   end Selected_Policy;

   function Presented_Fence return O.Fencing_Token is
      Text : constant String := Option ("--fence", "");
   begin
      if Text'Length not in 1 .. 20 or else (for some Byte of Text => Byte not in '0' .. '9')
        or else (Text'Length > 1 and then Text (Text'First) = '0')
      then
         raise Usage_Error with "--fence requires a canonical unsigned decimal token";
      end if;
      return O.Fencing_Token'Value (Text);
   exception
      when Constraint_Error => raise Usage_Error with "--fence exceeds the supported unsigned 64-bit range";
   end Presented_Fence;

   procedure Parse_Identities is
   begin
      if Command /= P.Start and then not O.Parse_Operation_Id (Option ("--operation", ""), Operation) then
         raise Usage_Error with "--operation requires a present caller identity";
      end if;
      if Command not in P.Status | P.Request_Bind
        and then not O.Parse_Worker_Id (Option ("--worker", ""), Worker)
      then
         raise Usage_Error with "--worker requires a present worker identity";
      end if;
   end Parse_Identities;

   procedure Open_Current_Database is
   begin
      declare
         Preflight : Ada_Quality.Reporting.Session;
      begin
         --  The wire service requires its advertised current schema. A malformed request or an unsupported
         --  database must not trigger an implicit migration; legacy database commands retain explicit migration.
         Ada_Quality.Reporting.Open (Preflight, DB_Path);
      end;
      Ada_Quality.Storage.Open (Item, DB_Path, Create_If_Missing => False);
      Ada_Quality.Storage.Integrity.Check (Item);
   end Open_Current_Database;

   procedure Bind_Request is
      Project : constant Positive := Positive_Option ("--project", "project");
      Attempt : constant String := Option ("--attempt", "");
      Policy : constant Ada_Quality.Policy.Quality_Policy := Selected_Policy;
   begin
      if Attempt = "" then raise Usage_Error with "request requires --attempt ID"; end if;
      Open_Current_Database;
      Request := E.Bind_Request (Item, Operation, Project, Policy, Attempt);
      Emit_Document (P.Render_Request (Request));
   end Bind_Request;

   procedure Start_Request is
      Path : constant String := Option ("--request", "");
      Policy : constant Ada_Quality.Policy.Quality_Policy := Selected_Policy;
   begin
      if Path = "" then raise Usage_Error with "start requires --request FILE"; end if;
      if not Project_Tools.Files.File_Exists (Path) then
         raise Usage_Error with "request must be an existing ordinary file";
      end if;
      Request := P.Parse_Request (Ada_Quality.Bounded_Files.Read (Path, P.Maximum_Request_Bytes));
      if Request.Scope /= O.Registered_Source then
         raise P.Unsupported_Contract with "candidate-source execution is not available";
      end if;
      Operation := Request.Operation;
      Open_Current_Database;
      Result := E.Execute (Item, Request, Worker, Policy);
   end Start_Request;

   procedure Recover_Request is
      Policy : constant Ada_Quality.Policy.Quality_Policy := Selected_Policy;
   begin
      Open_Current_Database;
      Result := S.Lookup (Item, Operation);
      if not Result.Found then raise Missing_Operation; end if;
      Result := E.Execute (Item, Result.Request, Worker, Policy);
   end Recover_Request;

   procedure Cancel_Request is
      Fence : constant O.Fencing_Token := Presented_Fence;
      Reason : constant String := Option ("--reason", "");
   begin
      if Reason'Length not in 1 .. 512 or else (for some Byte of Reason => Byte not in ' ' .. '~') then
         raise Usage_Error with "cancel requires a bounded nonempty printable --reason";
      end if;
      Open_Current_Database;
      Result := S.Lookup (Item, Operation);
      if not Result.Found then raise Missing_Operation; end if;
      if not O.Is_Terminal (Result.State) then
         Result := S.Cancel (Item, Operation, Worker, Fence, Reason);
      end if;
   end Cancel_Request;

   function Dispatch return Natural is
   begin
      Command := Action_For;
      Validate_Options (Ada_Quality.CLI_Metadata.Assessment_Operation_Command, Subcommand);
      declare
         Format : constant String := Selected_Output_Format ("json", "json", "assessment operations require JSON");
         pragma Unreferenced (Format);
      begin
         Terminal_Styles.Set_Color_Policy (Terminal_Styles.Color_Never);
      end;
      if Command = P.Capabilities then Emit_Document (P.Render_Capabilities); return 0; end if;
      Parse_Identities;
      if Command = P.Request_Bind then Bind_Request; return 0; end if;
      case Command is
         when P.Start => Start_Request;
         when P.Status => Open_Current_Database; Result := S.Lookup (Item, Operation);
         when P.Recover => Recover_Request;
         when P.Cancel => Cancel_Request;
         when P.Capabilities | P.Request_Bind => raise Program_Error;
      end case;
      Emit_Document (P.Render_Result (Command, Operation, Result));
      return (if Command in P.Start | P.Recover and then Result.State = O.Failed then 3 else 0);
   end Dispatch;

   function Handle_Request_Errors return Natural is
   begin
      return Dispatch;
   exception
      when Error : P.Invalid_Message | O.Invalid_Request | Usage_Error |
        Ada.IO_Exceptions.Name_Error | Ada.IO_Exceptions.Use_Error | Constraint_Error =>
         return Failure ("invalid_request", Ada.Exceptions.Exception_Message (Error), 2);
      when Error : P.Unsupported_Contract =>
         return Failure ("unsupported_contract", Ada.Exceptions.Exception_Message (Error), 4);
   end Handle_Request_Errors;

   function Handle_Store_Errors return Natural is
   begin
      return Handle_Request_Errors;
   exception
      when Error : S.Operation_Conflict =>
         return Failure ("operation_conflict", Ada.Exceptions.Exception_Message (Error), 4);
      when Error : S.Operation_Busy | Ada_Quality.Reporting.Busy_Error =>
         return Failure ("busy", Ada.Exceptions.Exception_Message (Error), 3);
      when Error : S.Lease_Lost => return Failure ("lease_lost", Ada.Exceptions.Exception_Message (Error), 3);
      when Missing_Operation => return Failure ("not_found", "assessment operation does not exist", 4);
      when Error : Ada_Quality.Reporting.Schema_Error =>
         return Failure ("unsupported_contract", Ada.Exceptions.Exception_Message (Error), 4);
      when Error : Ada_Quality.Storage.Storage_Error | Ada_Quality.Reporting.Reporting_Error |
        Ada_Quality.Reporting.Integrity_Error | Ada_Quality.Reporting.Limit_Error =>
         return Failure ("storage_error", Ada.Exceptions.Exception_Message (Error), 4);
   end Handle_Store_Errors;
begin
   return Handle_Store_Errors;
exception
   when Error : others =>  --  AQ: audited exception boundary
      return Failure ("execution_error", Ada.Exceptions.Exception_Message (Error), 3);
end Run_Operation;
