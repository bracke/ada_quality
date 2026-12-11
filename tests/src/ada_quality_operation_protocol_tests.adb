with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with AUnit.Assertions;
with Ada_Quality.Assessment_Operations;
with Ada_Quality.Operation_Protocol;
with Ada_Quality.Policy;
with Ada_Quality.Storage.Operations;
with Ada_Quality_JSON_Contract_Testing;
with Jsonlib.Documents;
with Jsonlib.Errors;
with Jsonlib.Parsers;
with Project_Tools.Files;
with Ada.Directories;

package body Ada_Quality_Operation_Protocol_Tests is
   use Ada.Strings.Unbounded;
   use AUnit.Assertions;
   use Jsonlib.Documents;
   package O renames Ada_Quality.Assessment_Operations;
   package P renames Ada_Quality.Operation_Protocol;
   use type O.Request_Digest;
   use type O.Operation_State;

   procedure Check_Schema (Text, Schema : String) is
      Root : constant String := Project_Tools.Files.Find_Root_Upward
        (Ada.Directories.Current_Directory, "ada_quality.gpr");
      Diagnostic : Unbounded_String;
   begin
      declare
         Valid : constant Boolean := Ada_Quality_JSON_Contract_Testing.Conforms
           (Text, Project_Tools.Files.Read_Raw_File (Root & "/docs/" & Schema), Diagnostic,
            Schema_Directory => Root & "/docs");
      begin
         Assert (Valid, "operation schema mismatch in " & Schema & ": " & To_String (Diagnostic));
      end;
   end Check_Schema;

   function Request return O.Assessment_Request is
      Value : O.Assessment_Request;
   begin
      Assert (O.Parse_Operation_Id ("protocol:caller:1", Value.Operation), "protocol caller identity");
      Value.Database_Identity := To_Unbounded_String ("database-1");
      Value.Project := 17;
      Value.Project_Path := To_Unbounded_String ("/projects/a b");
      Value.Source_Fingerprint := To_Unbounded_String ("source=""quoted""\value");
      Value.Policy_Fingerprint := To_Unbounded_String (Ada_Quality.Policy.Fingerprint (Ada_Quality.Policy.Default));
      Value.Toolchain_Fingerprint := To_Unbounded_String ("toolchain-1");
      Value.Dependency_Fingerprint := To_Unbounded_String ("dependencies-1");
      Value.Profile_Fingerprint := To_Unbounded_String ("full-plan1");
      Value.Attempt_Identity := To_Unbounded_String ("attempt-1");
      return Value;
   end Request;

   function Replace (Text, From, Into : String) return String is
      Position : constant Natural := Ada.Strings.Fixed.Index (Text, From);
   begin
      Assert (Position /= 0, "protocol mutation token is present: " & From);
      return Text (Text'First .. Position - 1) & Into & Text (Position + From'Length .. Text'Last);
   end Replace;

   procedure Parse (Text : String; Doc : in out Document) is
      Error : Jsonlib.Errors.Error_Info;
   begin
      Jsonlib.Parsers.Parse (Text, Doc, Error);
      Assert (not Jsonlib.Errors.Failed (Error), "producer protocol output must be strict JSON");
   end Parse;

   procedure Refuse (Text : String; Unsupported : Boolean := False) is
      Rejected : Boolean := False;
   begin
      begin
         declare
            Value : constant O.Assessment_Request := P.Parse_Request (Text);
            pragma Unreferenced (Value);
         begin
            null;
         end;
      exception
         when P.Invalid_Message | O.Invalid_Request => Rejected := not Unsupported;
         when P.Unsupported_Contract => Rejected := Unsupported;
      end;
      Assert (Rejected, "malformed or unsupported request was accepted or misclassified");
   end Refuse;

   procedure Check_Requests is
      Original : constant O.Assessment_Request := Request;
      Encoded : constant String := P.Render_Request (Original);
      Decoded : constant O.Assessment_Request := P.Parse_Request (Encoded);
      Candidate : O.Assessment_Request := Original;
   begin
      Assert (O.Digest (Decoded) = O.Digest (Original), "wire round trip changed an immutable binding");
      Check_Schema (Encoded, "assessment-operation-request.schema.json");
      Assert (Decoded.Policy_Fingerprint = Original.Policy_Fingerprint,
              "wire codec trimmed the actual owner's leading policy-image blank");
      Refuse ("");
      Refuse ("[]");
      Refuse ([1 .. P.Maximum_Request_Bytes + 1 => ' ']);
      Refuse (Encoded & " trailing");
      Refuse (Replace (Encoded, "{", "{""unexpected"":0,"));
      Refuse (Replace (Encoded, """request"":{", """request"":{""unexpected"":0,"));
      Refuse (Replace (Encoded, """schema_version"":1", """schema_version"":1,""schema_version"":1"));
      Refuse (Replace (Encoded, """schema_version"":1", """schema_version"":2"), Unsupported => True);
      Refuse (Replace (Encoded, "assessment-operation-v1", "assessment-operation-v9"), Unsupported => True);
      Refuse (Replace (Encoded, "assessment-operation-request", "assessment-result"), Unsupported => True);
      Refuse (Replace (Encoded, """version"":1", """version"":2"), Unsupported => True);
      Refuse (Replace (Encoded, """scope"":""registered""", """scope"":""unknown"""), Unsupported => True);
      Refuse (Replace (Encoded, """project_id"":17", """project_id"":0"));
      Refuse (Replace (Encoded, """project_id"":17", """project_id"":17.0"));
      Refuse (Replace (Encoded, """project_id"":17", """project_id"":""17"""));
      Refuse (Replace (Encoded, "full-plan1", ""));
      Refuse (Replace (Encoded, """profile_fingerprint""", """unknown_profile"""));
      Candidate.Scope := O.Candidate_Source;
      Candidate.Scope_Identity := To_Unbounded_String ("candidate-1");
      Assert (O.Parse_Manifest_Digest ([1 .. 64 => '0'], Candidate.Candidate_Manifest), "candidate wire fixture");
      Assert (O.Digest (P.Parse_Request (P.Render_Request (Candidate))) = O.Digest (Candidate),
              "known candidate-domain data must remain distinct from service capability authorization");
      Check_Schema (P.Render_Request (Candidate), "assessment-operation-request.schema.json");
   end Check_Requests;

   procedure Check_Capabilities is
      Doc : Document;
   begin
      Parse (P.Render_Capabilities, Doc);
      Check_Schema (P.Render_Capabilities, "assessment-operation-capabilities.schema.json");
      Assert (Doc.As_String (Doc.Member (Doc.Root, "contract")) = P.Contract, "capabilities contract identity");
      Assert (not Doc.As_Boolean (Doc.Member (Doc.Root, "candidate_source")),
              "candidate-source execution must not be advertised before qualification");
      Assert (Doc.As_Integer (Doc.Member (Doc.Root, "maximum_lease_seconds")) = 3_600,
              "capabilities must expose the actual producer lease bound");
      Assert (Doc.Length (Doc.Member (Doc.Root, "commands")) = P.Action'Pos (P.Action'Last) + 1,
              "capabilities omit a supported command");
   end Check_Capabilities;

   procedure Check_Results is
      Doc : Document;
      Value : Ada_Quality.Storage.Operations.Snapshot;
      Original : constant O.Assessment_Request := Request;
      Worker : O.Worker_Id;
      Refused : Boolean := False;
   begin
      Parse (P.Render_Result (P.Status, Original.Operation, Value), Doc);
      Check_Schema (P.Render_Result (P.Status, Original.Operation, Value), "assessment-operation.schema.json");
      Assert (not Doc.As_Boolean (Doc.Member (Doc.Root, "found"))
              and then not Doc.Has_Member (Doc.Root, "request"), "an absent lookup invented request evidence");
      Value.Found := True;
      Value.Request := Original;
      Value.Digest := O.Digest (Original);
      Value.Run_Id := 42;
      Assert (O.Parse_Worker_Id ("protocol-worker", Worker), "response worker fixture");
      for State in O.Operation_State loop
         Value.State := State;
         Value.Fence := (if State = O.Prepared then 0 else O.Fencing_Token'Last);
         declare
            Empty : O.Worker_Id;
         begin
            Value.Worker := (if State in O.Running | O.Recovering then Worker else Empty);
         end;
         Value.Lease_Expires_At := (if State in O.Running | O.Recovering then O.Lease_Instant'Last else 0);
         Parse (P.Render_Result (P.Status, Original.Operation, Value), Doc);
         Check_Schema (P.Render_Result (P.Status, Original.Operation, Value), "assessment-operation.schema.json");
         Assert (Doc.As_String (Doc.Member (Doc.Root, "state")) = O.Image (State), "response lifecycle spelling");
         Assert (Doc.As_Boolean (Doc.Member (Doc.Root, "terminal")) = O.Is_Terminal (State),
                 "response terminal classification contradicts its lifecycle");
         if State /= O.Prepared then
            Assert (Doc.As_String (Doc.Member (Doc.Root, "fence")) = "18446744073709551615",
                    "unsigned fence lost precision in JSON");
         end if;
      end loop;
      Value.State := O.Failed;
      Value.Fence := 0;
      begin
         declare
            Unexpected : constant String := P.Render_Result (P.Start, Original.Operation, Value);
            pragma Unreferenced (Unexpected);
         begin
            null;
         end;
      exception
         when P.Invalid_Message => Refused := True;
      end;
      Assert (Refused, "a failed terminal receipt without ownership evidence was serialized");
      Parse (P.Render_Error (P.Cancel, "lease_lost", "worker expired"), Doc);
      Check_Schema (P.Render_Error (P.Cancel, "lease_lost", "worker expired"),
                    "assessment-operation-error.schema.json");
      Assert (Doc.As_String (Doc.Member (Doc.Root, "classification")) = "error"
              and then not Doc.Has_Member (Doc.Root, "run_id"), "protocol error invented an assessment result");
      Parse (P.Render_Error ("unknown", "unsupported_contract", "unknown action"), Doc);
      Assert (Doc.As_String (Doc.Member (Doc.Root, "command")) = "unknown", "error replaced its discriminator");
   end Check_Results;

   procedure Run is
      Diagnostic : Unbounded_String;
      function Conforms (Text, Schema : String) return Boolean is
        (Ada_Quality_JSON_Contract_Testing.Conforms (Text, Schema, Diagnostic));
   begin
      Assert (Conforms ("""a""", "{""type"":""string"",""maxLength"":1}"),
              "schema maxLength boundary must remain inclusive");
      Assert (not Conforms ("""aa""", "{""type"":""string"",""maxLength"":1}"),
              "schema validator ignored an excessive string length");
      Assert (Conforms ("""" & Character'Val (16#C3#) & Character'Val (16#A6#) & """",
              "{""type"":""string"",""minLength"":1,""maxLength"":1}"),
              "JSON Schema string bounds must count Unicode characters");
      declare
         Schema : constant String := "{""type"":""array"",""prefixItems"":[{""const"":1},"
           & "{""type"":""string""}],""items"":false}";
      begin
         Assert (Conforms ("[1,""ok""]", Schema), "schema prefix items rejected their declared values");
         Assert (not Conforms ("[1,2]", Schema), "schema prefix item types were not enforced");
         Assert (not Conforms ("[1,""ok"",3]", Schema), "false items schema accepted an extra array element");
      end;
      Check_Requests;
      Check_Capabilities;
      Check_Results;
   end Run;
end Ada_Quality_Operation_Protocol_Tests;
