with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada_Quality.JSON_Support;
with Ada_Quality.Reporting;
with Jsonlib.Documents;
with Jsonlib.Errors;
with Jsonlib.Parsers;

package body Ada_Quality.Operation_Protocol is
   use Ada.Strings.Unbounded;
   use Jsonlib.Documents;
   use type O.Validation_Code;
   use type O.Request_Digest;
   use type O.Operation_State;
   use type O.Fencing_Token;
   use type O.Lease_Instant;
   use type O.Operation_Id;

   function Image (Command : Action) return String is
     (case Command is when Capabilities => "capabilities", when Request_Bind => "request",
      when Start => "start", when Status => "status",
      when Recover => "recover", when Cancel => "cancel");

   procedure Require (Condition : Boolean; Detail : String) is
   begin
      if not Condition then raise Invalid_Message with Detail; end if;
   end Require;

   function Envelope (Doc : in out Document; Kind : String) return Node is
      Root : constant Node := Doc.New_Object;
   begin
      Doc.Set_Root (Root);
      Doc.Insert (Root, "schema_version", Doc.New_Integer (1));
      Doc.Insert (Root, "contract", Doc.New_String (Contract));
      Doc.Insert (Root, "kind", Doc.New_String (Kind));
      return Root;
   end Envelope;

   function Request_Node (Doc : in out Document; Value : O.Assessment_Request) return Node is
      Result : constant Node := Doc.New_Object;

      procedure Put (Name, Text : String) is
      begin
         Doc.Insert (Result, Name, Doc.New_String (Text));
      end Put;
   begin
      if O.Validate (Value).Code /= O.Valid_Request then raise O.Invalid_Request; end if;
      Doc.Insert (Result, "version", Doc.New_Integer (Long_Long_Integer (Value.Version)));
      Put ("operation", O.Image (Value.Operation));
      Put ("database_identity", To_String (Value.Database_Identity));
      Doc.Insert (Result, "project_id", Doc.New_Integer (Long_Long_Integer (Value.Project)));
      Put ("project_path", To_String (Value.Project_Path));
      Put ("scope", O.Image (Value.Scope));
      Put ("scope_identity", To_String (Value.Scope_Identity));
      Put ("candidate_manifest_sha256",
           (if O.Is_Present (Value.Candidate_Manifest) then O.Image (Value.Candidate_Manifest) else ""));
      Put ("source_fingerprint", To_String (Value.Source_Fingerprint));
      Put ("policy_fingerprint", To_String (Value.Policy_Fingerprint));
      Put ("toolchain_fingerprint", To_String (Value.Toolchain_Fingerprint));
      Put ("dependency_fingerprint", To_String (Value.Dependency_Fingerprint));
      Put ("profile_fingerprint", To_String (Value.Profile_Fingerprint));
      Put ("attempt_identity", To_String (Value.Attempt_Identity));
      return Result;
   end Request_Node;

   function Render_Request (Value : O.Assessment_Request) return String is
      Doc : Document;
      Root : constant Node := Envelope (Doc, "assessment-operation-request");
   begin
      Doc.Insert (Root, "request", Request_Node (Doc, Value));
      declare
         Text : constant String := JSON_Support.Serialize (Doc, Pretty => False);
      begin
         Require (Text'Length <= Maximum_Request_Bytes, "encoded request exceeds the wire input bound");
         return Text;
      end;
   end Render_Request;

   function Field (Doc : Document; Object : Node; Name : String; Expected : Value_Kind) return Node is
      Value : constant Node := Doc.Member (Object, Name);
   begin
      Require (Is_Present (Value), "missing mandatory field: " & Name);
      Require (Doc.Kind (Value) = Expected, "incorrect field type: " & Name);
      return Value;
   end Field;

   function Text (Doc : Document; Object : Node; Name : String) return String is
     (Doc.As_String (Field (Doc, Object, Name, String_Value)));

   function Number (Doc : Document; Object : Node; Name : String) return Long_Long_Integer is
     (Doc.As_Integer (Field (Doc, Object, Name, Integer_Value)));

   procedure Check_Envelope (Doc : Document) is
      Root : constant Node := Doc.Root;
   begin
      Require (Is_Present (Root) and then Doc.Kind (Root) = Object_Value, "request envelope must be an object");
      if Number (Doc, Root, "schema_version") /= 1 or else Text (Doc, Root, "contract") /= Contract
        or else Text (Doc, Root, "kind") /= "assessment-operation-request"
      then
         raise Unsupported_Contract with "unsupported assessment operation request envelope";
      end if;
      Require (Doc.Length (Root) = 4, "request envelope has unknown or missing fields");
   end Check_Envelope;

   procedure Read_Identity (Doc : Document; Body_Node : Node; Value : out O.Assessment_Request) is
      Project : constant Long_Long_Integer := Number (Doc, Body_Node, "project_id");
      Manifest : constant String := Text (Doc, Body_Node, "candidate_manifest_sha256");
   begin
      if Number (Doc, Body_Node, "version") /= Long_Long_Integer (O.Contract_Version) then
         raise Unsupported_Contract with "unsupported assessment request domain version";
      end if;
      Require (Project in 1 .. Long_Long_Integer (O.Project_Id'Last), "invalid registered project identity");
      Value.Project := O.Project_Id (Project);
      Require (O.Parse_Operation_Id (Text (Doc, Body_Node, "operation"), Value.Operation), "invalid caller identity");
      if not O.Parse_Scope (Text (Doc, Body_Node, "scope"), Value.Scope) then
         raise Unsupported_Contract with "unsupported assessment scope";
      end if;
      Require (Manifest = "" or else O.Parse_Manifest_Digest (Manifest, Value.Candidate_Manifest),
               "invalid candidate manifest digest");
   end Read_Identity;

   procedure Read_Bindings (Doc : Document; Body_Node : Node; Value : in out O.Assessment_Request) is
   begin
      Value.Database_Identity := To_Unbounded_String (Text (Doc, Body_Node, "database_identity"));
      Value.Project_Path := To_Unbounded_String (Text (Doc, Body_Node, "project_path"));
      Value.Scope_Identity := To_Unbounded_String (Text (Doc, Body_Node, "scope_identity"));
      Value.Source_Fingerprint := To_Unbounded_String (Text (Doc, Body_Node, "source_fingerprint"));
      Value.Policy_Fingerprint := To_Unbounded_String (Text (Doc, Body_Node, "policy_fingerprint"));
      Value.Toolchain_Fingerprint := To_Unbounded_String (Text (Doc, Body_Node, "toolchain_fingerprint"));
      Value.Dependency_Fingerprint := To_Unbounded_String (Text (Doc, Body_Node, "dependency_fingerprint"));
      Value.Profile_Fingerprint := To_Unbounded_String (Text (Doc, Body_Node, "profile_fingerprint"));
      Value.Attempt_Identity := To_Unbounded_String (Text (Doc, Body_Node, "attempt_identity"));
   end Read_Bindings;

   function Parse_Request (Text : String) return O.Assessment_Request is
      Doc : Document;
      Error : Jsonlib.Errors.Error_Info;
      Value : O.Assessment_Request;
      Body_Node : Node;
   begin
      Require (Text'Length in 1 .. Maximum_Request_Bytes, "request exceeds its input bound or is empty");
      Jsonlib.Parsers.Parse
        (Text, Doc, Error, (Max_Depth => 4, Max_Length => Maximum_Request_Bytes,
                           Duplicates => Jsonlib.Parsers.Refuse_Duplicates));
      Require (not Jsonlib.Errors.Failed (Error), "malformed or duplicate assessment operation JSON");
      Check_Envelope (Doc);
      Body_Node := Field (Doc, Doc.Root, "request", Object_Value);
      Require (Doc.Length (Body_Node) = 14, "request has unknown or missing fields");
      Read_Identity (Doc, Body_Node, Value);
      Read_Bindings (Doc, Body_Node, Value);
      if O.Validate (Value).Code /= O.Valid_Request then
         raise O.Invalid_Request with "invalid request bindings";
      end if;
      return Value;
   end Parse_Request;

   function Render_Capabilities return String is
      Doc : Document;
      Root : constant Node := Envelope (Doc, "assessment-operation-capabilities");
      Commands : constant Node := Doc.New_Array;
   begin
      Doc.Insert (Root, "command", Doc.New_String (Image (Capabilities)));
      Doc.Insert (Root, "database_schema_version", Doc.New_Integer (Long_Long_Integer (Reporting.Supported_Schema)));
      Doc.Insert (Root, "registered_source", Doc.New_Boolean (True));
      Doc.Insert (Root, "candidate_source", Doc.New_Boolean (False));
      Doc.Insert (Root, "maximum_lease_seconds",
                  Doc.New_Integer (Long_Long_Integer (Storage.Operations.Lease_Seconds'Last)));
      Doc.Insert (Root, "request_maximum_bytes", Doc.New_Integer (Long_Long_Integer (Maximum_Request_Bytes)));
      Doc.Insert (Root, "unsigned_64_encoding", Doc.New_String ("canonical-decimal-string"));
      for Command in Action loop Doc.Append (Commands, Doc.New_String (Image (Command))); end loop;
      Doc.Insert (Root, "commands", Commands);
      return JSON_Support.Serialize (Doc, Pretty => False);
   end Render_Capabilities;

   procedure Check_Ownership (Value : Storage.Operations.Snapshot) is
   begin
      case Value.State is
         when O.Prepared => Require (Value.Fence = 0, "prepared result claims prior ownership");
         when O.Cancelled => null;
         when others => Require (Value.Fence > 0, "owned or terminal result lost its fence");
      end case;
      if Value.State in O.Running | O.Recovering then
         Require (O.Is_Present (Value.Worker) and then Value.Lease_Expires_At > 0,
                  "leased result has no complete ownership evidence");
      else
         Require (not O.Is_Present (Value.Worker) and then Value.Lease_Expires_At = 0,
                  "unowned result retains lease authority");
      end if;
   end Check_Ownership;

   procedure Check_Result (Operation : O.Operation_Id; Value : Storage.Operations.Snapshot) is
   begin
      Require (O.Is_Present (Operation), "result has no requested caller identity");
      if not Value.Found then
         Require (Value.Run_Id = 0 and then not O.Is_Present (Value.Digest), "missing lookup claims an assessment");
         return;
      end if;
      Require (O.Validate (Value.Request).Code = O.Valid_Request and then Value.Request.Operation = Operation,
               "result request does not match the caller identity");
      Require (Value.Run_Id > 0 and then Value.Digest = O.Digest (Value.Request), "result has no exact request/run");
      Check_Ownership (Value);
   end Check_Result;

   function Classification (State : O.Operation_State) return String is
     (case State is when O.Prepared => "prepared", when O.Running | O.Recovering => "in_progress",
      when O.Interrupted => "interrupted", when O.Completed => "completed", when O.Failed => "failed",
      when O.Cancelled => "cancelled");

   function Render_Result
     (Command : Action; Operation : O.Operation_Id; Value : Storage.Operations.Snapshot) return String
   is
      Doc : Document;
      Root : constant Node := Envelope (Doc, "assessment-operation");
   begin
      Require (Command not in Capabilities | Request_Bind, "command requires its separate response contract");
      Check_Result (Operation, Value);
      Doc.Insert (Root, "command", Doc.New_String (Image (Command)));
      Doc.Insert (Root, "operation", Doc.New_String (O.Image (Operation)));
      Doc.Insert (Root, "found", Doc.New_Boolean (Value.Found));
      Doc.Insert (Root, "classification",
                  Doc.New_String (if Value.Found then Classification (Value.State) else "absent"));
      if Value.Found then
         Doc.Insert (Root, "request", Request_Node (Doc, Value.Request));
         Doc.Insert (Root, "request_sha256", Doc.New_String (O.Image (Value.Digest)));
         Doc.Insert (Root, "run_id", Doc.New_Integer (Long_Long_Integer (Value.Run_Id)));
         Doc.Insert (Root, "state", Doc.New_String (O.Image (Value.State)));
         Doc.Insert (Root, "terminal", Doc.New_Boolean (O.Is_Terminal (Value.State)));
         Doc.Insert (Root, "fence", Doc.New_String (Ada.Strings.Fixed.Trim (Value.Fence'Image, Ada.Strings.Both)));
         Doc.Insert (Root, "worker",
                     Doc.New_String (if O.Is_Present (Value.Worker) then O.Image (Value.Worker) else ""));
         Doc.Insert (Root, "lease_expires_at_ms",
                     Doc.New_String (Ada.Strings.Fixed.Trim (Value.Lease_Expires_At'Image, Ada.Strings.Both)));
      end if;
      return JSON_Support.Serialize (Doc, Pretty => False);
   end Render_Result;

   function Render_Error (Command : Action; Code, Message : String) return String is
     (Render_Error (Image (Command), Code, Message));

   function Render_Error (Command, Code, Message : String) return String is
      Doc : Document;
      Root : constant Node := Envelope (Doc, "assessment-operation-error");
   begin
      Require (Code'Length in 1 .. 128 and then Message'Length in 1 .. 1_024, "invalid error document bounds");
      Require (Command'Length <= 128, "invalid error command bound");
      Doc.Insert (Root, "command", Doc.New_String (Command));
      Doc.Insert (Root, "classification", Doc.New_String ("error"));
      Doc.Insert (Root, "code", Doc.New_String (Code));
      Doc.Insert (Root, "message", Doc.New_String (Message));
      return JSON_Support.Serialize (Doc, Pretty => False);
   end Render_Error;
end Ada_Quality.Operation_Protocol;
