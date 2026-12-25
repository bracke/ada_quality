with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada_Quality.Candidate_Hashes;
with Ada_Quality.Checks;
with Ada_Quality.Execution;
with Ada_Quality.Project_Inventory;
with CryptoLib.Hashes;
with Hostkit.Directory_Listing;
with Hostkit.Fs;
with Hostkit.Metadata;
with Interfaces;
with Jsonlib.Documents;
with Jsonlib.Errors;
with Jsonlib.Parsers;
with Project_Tools.Processes;

package body Ada_Quality.Candidate_Sources is
   use type Hostkit.Fs.Entry_Kind;
   use type Hostkit.Metadata.Entry_Revision;
   use type Interfaces.Unsigned_64;
   use type Jsonlib.Documents.Value_Kind;
   use type Execution.Run_Status;
   use type Assessment_Operations.Manifest_Digest;
   package D renames Jsonlib.Documents;
   package H renames Candidate_Hashes;
   package P renames Project_Tools.Processes;
   package O renames Assessment_Operations;
   Maximum_Response : constant := 8 * 1_024 * 1_024;
   Maximum_File : constant := 256 * 1_024 * 1_024;
   Metadata_Keys : constant array (Positive range 1 .. 17) of Unbounded_String :=
     [To_Unbounded_String ("agent"), To_Unbounded_String ("answer_sha256"), To_Unbounded_String ("base"),
      To_Unbounded_String ("binding_sha256"), To_Unbounded_String ("configuration_fingerprint"),
      To_Unbounded_String ("context"), To_Unbounded_String ("context_sha256"), To_Unbounded_String ("file_count"),
      To_Unbounded_String ("generation"), To_Unbounded_String ("id"), To_Unbounded_String ("invocation"),
      To_Unbounded_String ("invocation_sha256"), To_Unbounded_String ("project"), To_Unbounded_String ("selection"),
      To_Unbounded_String ("source_fingerprint"), To_Unbounded_String ("task"), To_Unbounded_String ("workspace")];

   procedure Require (Condition : Boolean; Why : String) is
   begin
      if not Condition then raise Incompatible_Candidate with Why; end if;
   end Require;

   function Image (Value : Natural) return String
   is (Ada.Strings.Fixed.Trim (Value'Image, Ada.Strings.Both));

   function SHA256 (Text : String) return Boolean is
      Digest : O.Manifest_Digest;
   begin
      return O.Parse_Manifest_Digest (Text, Digest);
   end SHA256;

   function Field (Doc : D.Document; Object : D.Node; Key : String; Kind : D.Value_Kind) return D.Node is
      Value : constant D.Node := Doc.Member (Object, Key);
   begin
      Require (Doc.Kind (Value) = Kind, "missing or mistyped native candidate field: " & Key);
      return Value;
   end Field;

   function Text (Doc : D.Document; Object : D.Node; Key : String) return String
   is (Doc.As_String (Field (Doc, Object, Key, D.String_Value)));

   function Metadata (Value : View; Key : String) return String is
   begin
      for Index in Metadata_Keys'Range loop
         if To_String (Metadata_Keys (Index)) = Key then return To_String (Value.Native_Metadata (Index)); end if;
      end loop;
      raise Incompatible_Candidate with "unknown native metadata field";
   end Metadata;

   function Within (Path, Root : String) return Boolean
   is (Path'Length > Root'Length and then Path (Path'First .. Path'First + Root'Length - 1) = Root
       and then Path (Path'First + Root'Length) = '/');

   function Safe_Relative (Path : String) return Boolean is
   begin
      if Path'Length not in 1 .. 4_096 or else Path (Path'First) = '/' or else Path (Path'Last) = '/'
        or else (for some Byte of Path => Byte < ' ' or else Byte = ASCII.DEL or else Byte = '\')
      then return False;
      end if;
      return Ada.Strings.Fixed.Index ("/" & Path & "/", "/../") = 0
        and then Ada.Strings.Fixed.Index ("/" & Path & "/", "/./") = 0
        and then Ada.Strings.Fixed.Index (Path, "//") = 0;
   end Safe_Relative;

   procedure Check_Path (Path : String; Directory : Boolean) is
   begin
      Require (Path'Length in 1 .. 4_096 and then Path (Path'First) = '/', "candidate path is not absolute");
      for Index in Path'Range loop
         Require (Path (Index) >= ' ' and then Path (Index) /= ASCII.DEL, "unsafe native candidate path");
         if Path (Index) = '/' and then Index > Path'First then
            Require (not Hostkit.Fs.Is_Link (Path (Path'First .. Index - 1)), "linked native candidate ancestor");
         end if;
      end loop;
      Require (not Hostkit.Fs.Is_Link (Path), "linked native candidate path");
      Require (Ada.Directories.Full_Name (Path) = Path, "noncanonical native candidate path");
      Require (Hostkit.Fs.Kind_Of (Path) =
                 (if Directory then Hostkit.Fs.Directory_Entry else Hostkit.Fs.Ordinary_File_Entry),
               "unavailable native candidate path");
   end Check_Path;

   function Query (Project, Runner, Command : String; Extra : P.Argument_Vectors.Vector) return D.Document is
      Args : P.Argument_Vectors.Vector := P.Arguments ([P.Argument ("work"), P.Argument (Command)]);
      Error : Jsonlib.Errors.Error_Info;
   begin
      for Value of Extra loop Args.Append (Value); end loop;
      Args.Append (P.Argument ("--format"));
      Args.Append (P.Argument ("json"));
      return Doc : D.Document do
      declare
         Result : constant Execution.Run_Result := Execution.Run
           (Project, Runner, Args, Timeout_Seconds => 30, Maximum_Bytes => Maximum_Response);
      begin
         Require (Result.Status = Execution.Completed and then Result.Exit_Code = 0 and then not Result.Truncated,
                  "native candidate owner did not return complete successful evidence");
         Jsonlib.Parsers.Parse
           (To_String (Result.Output), Doc, Error,
            (Max_Depth => 8, Max_Length => Maximum_Response, Duplicates => Jsonlib.Parsers.Refuse_Duplicates));
         Require (not Jsonlib.Errors.Failed (Error), "malformed or duplicate native candidate JSON");
      end;
      Require (Doc.Kind (Doc.Root) = D.Object_Value
               and then Doc.As_Integer (Field (Doc, Doc.Root, "schema_version", D.Integer_Value)) = 1,
               "unsupported native candidate protocol version");
      end return;
   end Query;

   procedure Check_Capabilities (Doc : D.Document) is
      Root : constant D.Node := Doc.Root;
      Expected_Fields : Natural := 10;

      procedure Check_Optional_Contract (Name, Contract : String; Alternative : String := "") is
         Value : constant D.Node := Doc.Member (Root, Name);
      begin
         if D.Is_Present (Value) then
            declare
               Actual : constant String := Text (Doc, Root, Name);
            begin
               Require (Actual = Contract or else (Alternative /= "" and then Actual = Alternative),
                        "unsupported native capability contract: " & Name);
            end;
            Expected_Fields := Expected_Fields + 1;
         end if;
      end Check_Optional_Contract;
   begin
      Check_Optional_Contract
        ("qualified_integration_contract", "qualified-integration-v1", "qualified-integration-v2");
      Check_Optional_Contract ("qualified_recovery_contract", "qualified-recovery-v1");
      Require (not D.Is_Present (Doc.Member (Root, "qualified_recovery_contract"))
               or else D.Is_Present (Doc.Member (Root, "qualified_integration_contract")),
               "qualified recovery capability has no integration contract");
      Require (Doc.Length (Root) = Expected_Fields and then Text (Doc, Root, "kind") = "work-capabilities",
               "unsupported native work capabilities");
      Require (Text (Doc, Root, "candidate_contract") = "native-candidate-v1"
               and then Doc.As_Boolean (Field (Doc, Root, "immutable_candidates", D.Boolean_Value))
               and then Doc.As_Boolean (Field (Doc, Root, "noninteractive", D.Boolean_Value))
               and then Doc.As_Boolean (Field (Doc, Root, "workspace_isolation", D.Boolean_Value)),
               "native immutable candidate capability is unavailable");
      declare
         Commands : constant D.Node := Field (Doc, Root, "commands", D.Array_Value);
         Found : Boolean := False;
      begin
         for Index in 1 .. Doc.Length (Commands) loop
            Require (Doc.Kind (Doc.Element (Commands, Index)) = D.String_Value, "invalid native command inventory");
            Found := Found or else Doc.As_String (Doc.Element (Commands, Index)) = "candidate-status";
         end loop;
         Require (Found, "native candidate lookup is unavailable");
      end;
   end Check_Capabilities;

   function Decode (Doc : D.Document; Registered, Runner, Expected : String) return View is separate;

   function Manifest_For (Value : View) return O.Manifest_Digest is
      Hash : CryptoLib.Hashes.SHA256_Context;
      Result : O.Manifest_Digest;
   begin
      CryptoLib.Hashes.Initialize_SHA256 (Hash);
      H.Frame (Hash, "ada-quality-native-candidate-manifest-v1");
      H.Frame (Hash, To_String (Value.Registered));
      H.Frame (Hash, To_String (Value.Source));
      for Index in Metadata_Keys'Range loop
         H.Frame (Hash, To_String (Metadata_Keys (Index)));
         H.Frame (Hash, To_String (Value.Native_Metadata (Index)));
      end loop;
      for File of Value.Files loop
         H.Frame (Hash, To_String (File.Path)); H.Frame (Hash, To_String (File.Digest));
         H.Frame (Hash, Image (File.Bytes)); H.Frame (Hash, Image (File.Executable));
      end loop;
      Require (O.Parse_Manifest_Digest (H.Finish (Hash), Result), "cannot encode candidate manifest binding");
      return Result;
   end Manifest_For;

   procedure Check_Inspection (Value : View; Doc : D.Document; Current_Only : Boolean := False) is
      Root : constant D.Node := Doc.Root;
   begin
      Require (Doc.Length (Root) = 20 and then Text (Doc, Root, "kind") = "work-operation"
               and then Text (Doc, Root, "core_state") = "verification"
               and then Text (Doc, Root, "project_identity") = Metadata (Value, "project")
               and then Text (Doc, Root, "task_id") = Metadata (Value, "task")
               and then Text (Doc, Root, "execution_generation") = Metadata (Value, "generation")
               and then Text (Doc, Root, "workspace_id") = Metadata (Value, "workspace")
               and then Text (Doc, Root, "source_fingerprint") /= ""
               and then (Current_Only or else
                 Text (Doc, Root, "source_fingerprint") = Metadata (Value, "source_fingerprint")),
               "candidate native source or current execution binding changed");
   end Check_Inspection;

   function Resolve (Registered_Root, Candidate_Id, Runner : String) return View is
      Value : View;
      Hash : CryptoLib.Hashes.SHA256_Context;
      Initial_Digest : Unbounded_String;
      Initial_Revision : Hostkit.Metadata.Entry_Revision;
   begin
      Check_Path (Registered_Root, Directory => True);
      Check_Path (Runner, Directory => False);
      Require (SHA256 (Candidate_Id), "invalid native candidate identity");
      Require (Hostkit.Metadata.Mode_Bits_Are_Native, "native executable permissions are unavailable");
      Initial_Revision := Hostkit.Metadata.Entry_Revision_Of (Runner);
      Initial_Digest := To_Unbounded_String (H.File_Digest (Runner, Maximum_Bytes => 256 * 1_024 * 1_024));
      declare
         Capabilities : constant D.Document := Query (Registered_Root, Runner, "capabilities", P.No_Arguments);
      begin
         Check_Capabilities (Capabilities);
      end;
      Value := Decode
        (Query (Registered_Root, Runner, "candidate-status", P.Arguments
           ([P.Argument ("--project"), P.Argument (Registered_Root),
             P.Argument ("--candidate-id"), P.Argument (Candidate_Id)])), Registered_Root, Runner, Candidate_Id);
      declare
         Args : P.Argument_Vectors.Vector := P.Arguments
           ([P.Argument ("--project"), P.Argument (Registered_Root),
             P.Argument ("--task"), P.Argument (Metadata (Value, "task"))]);
         Current : constant D.Document := Query (Registered_Root, Runner, "inspect", Args);
      begin
         if Text (Current, Current.Root, "source_fingerprint") = Metadata (Value, "source_fingerprint") then
            Check_Inspection (Value, Current);
         else
            --  Older manifests used stamps from the active workspace. Ask
            --  the owner to reconstruct that revision from the current
            --  project and verify the same complete binding again.
            Check_Inspection (Value, Current, Current_Only => True);
            Require (Metadata (Value, "source_fingerprint") /= "",
                     "missing historical candidate binding");
            Args.Append (P.Argument ("--workspace-id"));
            Args.Append (P.Argument (Metadata (Value, "workspace")));
            Check_Inspection (Value, Query (Registered_Root, Runner, "inspect", Args));
         end if;
      end;
      Value.Source_Print := To_Unbounded_String (Checks.Source_Fingerprint (Source_Path (Value)));
      Verify_Staged (Value, Source_Path (Value));
      Value.Manifest_Id := Manifest_For (Value);
      CryptoLib.Hashes.Initialize_SHA256 (Hash);
      H.Frame (Hash, "ada-quality-candidate-producer-v1");
      H.Frame (Hash, Runner);
      Require (Initial_Revision = Hostkit.Metadata.Entry_Revision_Of (Runner)
               and then To_String (Initial_Digest) = H.File_Digest (Runner, 256 * 1_024 * 1_024),
               "native candidate executable changed during resolution");
      H.Frame (Hash, To_String (Initial_Digest));
      H.Frame (Hash, "native-candidate-v1;readonly-status;current-native-execution");
      Value.Producer_Print := To_Unbounded_String (H.Finish (Hash));
      return Value;
   exception
      when Incompatible_Candidate => raise;
      when others =>  --  AQ: audited exception boundary
         --  Normalize failed metadata, process and JSON access; no incomplete source view escapes.
         raise Incompatible_Candidate with "native candidate resolution failed";
   end Resolve;

   function Identity (Value : View) return String
   is (if Value.Present then To_String (Value.Native_Id) else "");
   function Source_Path (Value : View) return String
   is (if Value.Present then To_String (Value.Source) else "");
   function Registered_Path (Value : View) return String
   is (if Value.Present then To_String (Value.Registered) else "");
   function Manifest (Value : View) return O.Manifest_Digest is (Value.Manifest_Id);
   function Fingerprint (Value : View) return String is (To_String (Value.Source_Print));
   function Producer_Fingerprint (Value : View) return String is (To_String (Value.Producer_Print));

   function Is_Current (Value : View) return Boolean is
   begin
      if not Value.Present then return False; end if;
      declare
         Current : constant View := Resolve
           (Registered_Path (Value), Identity (Value), To_String (Value.Runner));
      begin
         return Current.Manifest_Id = Value.Manifest_Id and then Current.Source_Print = Value.Source_Print
           and then Current.Producer_Print = Value.Producer_Print;
      end;
   exception
      when Incompatible_Candidate => return False;
   end Is_Current;

   procedure Verify_Staged (Value : View; Target : String; Before_Tools : Boolean := True) is
   begin
      Require (Value.Present, "absent candidate source view");
      Check_Path (Target, Directory => True);
      for File of Value.Files loop
         declare
            Path : constant String := Target & "/" & To_String (File.Path);
            State : constant Hostkit.Metadata.Entry_Revision := Hostkit.Metadata.Entry_Revision_Of (Path);
         begin
            if Before_Tools or else not Project_Inventory.Is_Generated_File (Target, Path) then
               Check_Path (Path, Directory => False);
               Require (State.Available and then State.Size = Hostkit.Metadata.Identity_Field (File.Bytes)
                        and then (Interfaces.Unsigned_64 (State.Mode) and 8#111#) =
                          Interfaces.Unsigned_64 (File.Executable)
                        and then H.File_Digest (Path, Maximum_File) = To_String (File.Digest)
                        and then State = Hostkit.Metadata.Entry_Revision_Of (Path),
                        "staged candidate file does not match the immutable source");
            end if;
         end;
      end loop;
      Require (Checks.Source_Fingerprint (Target) = Fingerprint (Value), "staged candidate source inventory changed");
   end Verify_Staged;

   procedure Copy_Into (Value : View; Target : String) is separate;
end Ada_Quality.Candidate_Sources;
