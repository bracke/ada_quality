with Ada_Quality.Assessment_Operations;
with Interfaces;

separate (Ada_Quality_Test_Suite)
procedure Run_Assessment_Operations_Test is
   package O renames Ada_Quality.Assessment_Operations;
   use type O.Validation_Code;
   use type O.Request_Field;
   use type O.Request_Digest;
   use type O.Operation_State;
   use type O.Assessment_Scope;
   use type O.Fencing_Token;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_64;

   function Valid_Request return O.Assessment_Request is
      Value : O.Assessment_Request;
   begin
      Assert (O.Parse_Operation_Id ("qm:assessment:1", Value.Operation), "parse valid caller identity");
      Value.Database_Identity := To_Unbounded_String ("registry-1");
      Value.Project := 17;
      Value.Project_Path := To_Unbounded_String ("/projects/alpha");
      Value.Source_Fingerprint := To_Unbounded_String ("opaque-source-v2:a");
      Value.Policy_Fingerprint := To_Unbounded_String ("policy-1");
      Value.Toolchain_Fingerprint := To_Unbounded_String ("toolchain-1");
      Value.Dependency_Fingerprint := To_Unbounded_String ("dependencies-1");
      Value.Profile_Fingerprint := To_Unbounded_String ("full-v1");
      Value.Attempt_Identity := To_Unbounded_String ("attempt-1");
      return Value;
   end Valid_Request;

   procedure Set_Binding (Value : in out O.Assessment_Request; Field : O.Request_Field; Text : String) is
      Bound : constant Ada.Strings.Unbounded.Unbounded_String := To_Unbounded_String (Text);
   begin
      case Field is
         when O.Database_Field => Value.Database_Identity := Bound;
         when O.Source_Field => Value.Source_Fingerprint := Bound;
         when O.Policy_Field => Value.Policy_Fingerprint := Bound;
         when O.Toolchain_Field => Value.Toolchain_Fingerprint := Bound;
         when O.Dependency_Field => Value.Dependency_Fingerprint := Bound;
         when O.Profile_Field => Value.Profile_Fingerprint := Bound;
         when O.Attempt_Field => Value.Attempt_Identity := Bound;
         when others => raise Program_Error with "unsupported test binding";
      end case;
   end Set_Binding;

   procedure Expect_Invalid (Value : O.Assessment_Request; Code : O.Validation_Code; Field : O.Request_Field) is
      Result : constant O.Validation_Result := O.Validate (Value);
      Rejected : Boolean := False;
   begin
      Assert (Result.Code = Code and then Result.Field = Field, "request validation: " & Field'Image);
      begin
         declare
            Ignored : constant O.Request_Digest := O.Digest (Value);
         begin
            Assert (False, "invalid request returned a digest; present=" & Boolean'Image (O.Is_Present (Ignored)));
         end;
      exception
         when O.Invalid_Request => Rejected := True;
      end;
      Assert (Rejected, "invalid bindings must never produce a request digest");
   end Expect_Invalid;

   Binding_Fields : constant array (Positive range <>) of O.Request_Field :=
     [O.Database_Field, O.Source_Field, O.Policy_Field, O.Toolchain_Field,
      O.Dependency_Field, O.Profile_Field, O.Attempt_Field];
   Base : constant O.Assessment_Request := Valid_Request;
   Base_Digest : constant O.Request_Digest := O.Digest (Base);

   procedure Check_Bindings is
      Unchecked : O.Validation_Result;
   begin
      Assert (Unchecked.Code = O.Not_Validated, "missing validation evidence never defaults to success");
      Assert (O.Validate (Base).Code = O.Valid_Request, "complete registered-source request");
      Assert (O.Digest (Base) = Base_Digest, "exact retry preserves request identity");
      for Field of Binding_Fields loop
         declare
            Value : O.Assessment_Request := Base;
         begin
            Set_Binding (Value, Field, "");
            Expect_Invalid (Value, O.Missing_Identity, Field);
            Set_Binding (Value, Field, [1 .. O.Maximum_Binding_Bytes + 1 => 'x']);
            Expect_Invalid (Value, O.Oversized_Identity, Field);
            Set_Binding (Value, Field, "bad" & ASCII.LF & "binding");
            Expect_Invalid (Value, O.Invalid_Identity, Field);
            Set_Binding (Value, Field, [1 .. O.Maximum_Binding_Bytes => 'x']);
            Assert (O.Validate (Value).Code = O.Valid_Request, "binding upper bound is inclusive");
            Assert (O.Digest (Value) /= Base_Digest, "every immutable binding changes the request digest");
         end;
      end loop;
      declare
         Value : O.Assessment_Request := Base;
         Exact : constant String := Ada_Quality.Policy.Fingerprint (Ada_Quality.Policy.Default);
      begin
         Value.Policy_Fingerprint := To_Unbounded_String (Exact);
         Assert (O.Validate (Value).Code = O.Valid_Request, "preserve the actual owner's decimal policy image");
         declare
            Original : constant O.Request_Digest := O.Digest (Value);
         begin
            Value.Policy_Fingerprint := To_Unbounded_String (Ada.Strings.Fixed.Trim (Exact, Ada.Strings.Both));
            Assert (O.Digest (Value) /= Original, "trimming an owner policy identity must change the request digest");
         end;
         Value.Policy_Fingerprint := To_Unbounded_String (" 01");
         Expect_Invalid (Value, O.Invalid_Identity, O.Policy_Field);
         Value.Policy_Fingerprint := To_Unbounded_String (" 18446744073709551616");
         Expect_Invalid (Value, O.Invalid_Identity, O.Policy_Field);
      end;
   end Check_Bindings;

   procedure Check_Project_Bindings is
      Value : O.Assessment_Request := Base;
   begin
      Value.Toolchain_Fingerprint := To_Unbounded_String (Unavailable_Toolchain_Fingerprint);
      Expect_Invalid (Value, O.Missing_Identity, O.Toolchain_Field);
      Value := Base;
      Value.Version := 2;
      Expect_Invalid (Value, O.Unsupported_Version, O.Version_Field);
      Value := Base;
      Value.Project := 0;
      Expect_Invalid (Value, O.Missing_Identity, O.Project_Field);
      Value.Project := 18;
      Assert (O.Digest (Value) /= Base_Digest, "project identity participates in the request binding");
      Value := Base;
      Value.Project_Path := Null_Unbounded_String;
      Expect_Invalid (Value, O.Missing_Identity, O.Project_Path_Field);
      Value.Project_Path := To_Unbounded_String ("/" & [1 .. O.Maximum_Project_Path_Bytes => 'x']);
      Expect_Invalid (Value, O.Oversized_Identity, O.Project_Path_Field);
      for Path of Project_Tools.Files.Name_List'
        [To_Unbounded_String ("relative"), To_Unbounded_String ("/a/../b"), To_Unbounded_String ("/a/./b"),
         To_Unbounded_String ("/a//b"), To_Unbounded_String ("/a/"), To_Unbounded_String ("/a/.."),
         To_Unbounded_String ("/a/."), To_Unbounded_String ("/a" & ASCII.NUL),
         To_Unbounded_String ("/" & Character'Val (16#C3#) & "(")]
      loop
         Value.Project_Path := Path;
         Expect_Invalid (Value, O.Invalid_Identity, O.Project_Path_Field);
      end loop;
      Value.Project_Path := To_Unbounded_String ("/projects/a b/" & Character'Val (16#C3#) & Character'Val (16#A6#));
      Assert (O.Validate (Value).Code = O.Valid_Request, "canonical paths preserve spaces and valid UTF-8 bytes");
      Assert (O.Digest (Value) /= Base_Digest, "canonical registered path participates in request binding");
      Value.Project_Path := To_Unbounded_String ("/");
      Assert (O.Validate (Value).Code = O.Valid_Request, "domain path validation does not invent execution authority");
   end Check_Project_Bindings;

   procedure Check_Identity_Parsers is
      Id : O.Operation_Id;
      Parsed : O.Request_Digest;
      Value : O.Assessment_Request := Base;
      Manifest : O.Manifest_Digest;
   begin
      Assert (not O.Is_Present (Id) and then not O.Is_Present (Parsed) and then not O.Is_Present (Manifest),
              "default identities are explicitly absent");
      Value.Operation := Id;
      Expect_Invalid (Value, O.Missing_Identity, O.Operation_Field);
      Assert (O.Parse_Operation_Id ([1 .. 128 => 'A'], Id), "maximum caller identity");
      Assert (O.Image (Id) = [1 .. 128 => 'A'], "caller identity preserves exact case");
      Assert (not O.Parse_Operation_Id ([1 .. 129 => 'A'], Id) and then not O.Is_Present (Id),
              "oversized parse clears a previously valid identity");
      for Text of Project_Tools.Files.Name_List'
        [Null_Unbounded_String, To_Unbounded_String ("bad id"), To_Unbounded_String ("bad/id"),
         To_Unbounded_String ("bad" & ASCII.NUL), To_Unbounded_String ("bad*id")]
      loop
         Assert (not O.Parse_Operation_Id (To_String (Text), Id), "reject malformed caller identity");
      end loop;
      Assert (O.Parse_Request_Digest (O.Image (Base_Digest), Parsed) and then Parsed = Base_Digest,
              "canonical request digest round trip");
      Assert (not O.Parse_Request_Digest ([1 .. 64 => 'A'], Parsed) and then not O.Is_Present (Parsed),
              "reject noncanonical uppercase digest and clear prior value");
      Assert (not O.Parse_Request_Digest ([1 .. 63 => 'a'], Parsed) and then not O.Is_Present (Parsed),
              "reject truncated digest");
      Assert (not O.Parse_Request_Digest ([1 .. 64 => 'g'], Parsed) and then not O.Is_Present (Parsed),
              "reject nonhex digest");
      Assert (O.Parse_Manifest_Digest ([1 .. 64 => '0'], Manifest), "explicit zero digest is not missing evidence");
      Assert (O.Image (Manifest) = [1 .. 64 => '0'], "manifest digest has its own typed representation");
      Assert (not O.Parse_Manifest_Digest ("", Manifest) and then not O.Is_Present (Manifest),
              "failed manifest parse clears prior presence");
   end Check_Identity_Parsers;

   procedure Check_Candidate_Bindings is
      Value : O.Assessment_Request := Base;
      Candidate_Digest : O.Request_Digest;
   begin
      Value.Scope := O.Candidate_Source;
      Expect_Invalid (Value, O.Missing_Identity, O.Scope_Identity_Field);
      Value.Scope_Identity := To_Unbounded_String ("candidate-1");
      Expect_Invalid (Value, O.Missing_Identity, O.Manifest_Field);
      Assert (O.Parse_Manifest_Digest ([1 .. 64 => 'a'], Value.Candidate_Manifest), "parse manifest");
      Assert (O.Validate (Value).Code = O.Valid_Request, "complete isolated candidate binding");
      Candidate_Digest := O.Digest (Value);
      Assert (Candidate_Digest /= Base_Digest, "candidate and registered evidence namespaces remain distinct");
      Value.Scope_Identity := To_Unbounded_String ("candidate-2");
      Assert (O.Digest (Value) /= Candidate_Digest, "candidate identity is bound");
      Value.Scope_Identity := To_Unbounded_String ("candidate-1");
      Assert (O.Parse_Manifest_Digest ([1 .. 64 => 'b'], Value.Candidate_Manifest), "parse changed manifest");
      Assert (O.Digest (Value) /= Candidate_Digest, "candidate manifest is bound");
      Value.Scope_Identity := To_Unbounded_String ([1 .. O.Maximum_Binding_Bytes + 1 => 'x']);
      Expect_Invalid (Value, O.Oversized_Identity, O.Scope_Identity_Field);
      Value.Scope_Identity := To_Unbounded_String ("bad scope");
      Expect_Invalid (Value, O.Invalid_Identity, O.Scope_Identity_Field);
      Value.Scope := O.Registered_Source;
      Expect_Invalid (Value, O.Invalid_Identity, O.Scope_Identity_Field);
      Value.Scope_Identity := Null_Unbounded_String;
      Expect_Invalid (Value, O.Invalid_Identity, O.Manifest_Field);
   end Check_Candidate_Bindings;

   procedure Check_Framing_Collisions is
      Left, Right : O.Assessment_Request := Base;
   begin
      Left.Source_Fingerprint := To_Unbounded_String ("a");
      Left.Policy_Fingerprint := To_Unbounded_String ("bc");
      Right.Source_Fingerprint := To_Unbounded_String ("ab");
      Right.Policy_Fingerprint := To_Unbounded_String ("c");
      Assert (O.Digest (Left) /= O.Digest (Right), "length framing rejects concatenation-boundary collisions");
      Assert (O.Parse_Operation_Id ("qm:assessment:2", Right.Operation), "parse second operation");
      Right.Source_Fingerprint := Base.Source_Fingerprint;
      Right.Policy_Fingerprint := Base.Policy_Fingerprint;
      Assert (O.Digest (Right) /= Base_Digest, "caller identity participates in request digest");
   end Check_Framing_Collisions;

   procedure Check_Lifecycle is
      Expected : constant array (O.Operation_State, O.Operation_State) of Boolean :=
        [O.Prepared => [O.Running | O.Cancelled => True, others => False],
         O.Running => [O.Completed | O.Failed | O.Interrupted | O.Cancelled => True, others => False],
         O.Interrupted => [O.Recovering | O.Cancelled => True, others => False],
         O.Recovering => [O.Running | O.Completed | O.Failed | O.Interrupted | O.Cancelled => True, others => False],
         others => [others => False]];
      Parsed : O.Operation_State;
   begin
      Assert (O.Image (O.Prepared) = "prepared" and then O.Image (O.Running) = "running"
              and then O.Image (O.Interrupted) = "interrupted" and then O.Image (O.Recovering) = "recovering"
              and then O.Image (O.Completed) = "completed" and then O.Image (O.Failed) = "failed"
              and then O.Image (O.Cancelled) = "cancelled", "normative seven-state operation protocol");
      for From in O.Operation_State loop
         Assert (O.Parse_State (O.Image (From), Parsed) and then Parsed = From, "state protocol round trip");
         Assert (O.Is_Terminal (From) = (From in O.Completed | O.Failed | O.Cancelled),
                 "terminal-state classification");
         for Into in O.Operation_State loop
            Assert (O.Transition_Allowed (From, Into) = Expected (From, Into), "exact lifecycle transition matrix");
         end loop;
      end loop;
      Assert (not O.Parse_State ("succeeded", Parsed) and then not O.Parse_State ("Completed", Parsed)
              and then not O.Parse_State (" completed", Parsed) and then not O.Parse_State ("requested", Parsed),
              "unknown or normalized states fail closed");
      Assert (not O.Transition_Allowed (O.Interrupted, O.Running),
              "an interrupted assessment must be reconciled by a fenced recovery owner before execution");
   end Check_Lifecycle;

   procedure Check_Scope_Parsing is
      Scope : O.Assessment_Scope;
   begin
      for Kind in O.Assessment_Scope loop
         Assert (O.Parse_Scope (O.Image (Kind), Scope) and then Scope = Kind, "scope protocol round trip");
      end loop;
      Assert (not O.Parse_Scope ("portfolio", Scope) and then not O.Parse_Scope ("Candidate", Scope),
              "unknown scope is not silently treated as a supported request");
   end Check_Scope_Parsing;

   procedure Check_Fences is
      Exhausted : Boolean := False;
   begin
      Assert (not O.Is_Current_Fence (0, 0) and then not O.Is_Current_Fence (0, 1)
              and then not O.Is_Current_Fence (1, 0) and then not O.Is_Current_Fence (1, 2),
              "missing and stale ownership generations cannot publish");
      Assert (O.Is_Current_Fence (1, 1) and then O.Is_Current_Fence (O.Fencing_Token'Last, O.Fencing_Token'Last),
              "matching nonzero ownership generations");
      Assert (O.Next_Fence (0) = 1 and then O.Next_Fence (O.Fencing_Token'Last - 1) = O.Fencing_Token'Last,
              "fence allocation is strictly monotonic at both boundaries");
      begin
         declare
            Unexpected : constant O.Fencing_Token := O.Next_Fence (O.Fencing_Token'Last);
         begin
            Assert (False, "exhausted fence returned" & Unexpected'Image);
         end;
      exception
         when O.Invalid_Request => Exhausted := True;
      end;
      Assert (Exhausted, "fence exhaustion is rejected instead of wrapping");
   end Check_Fences;

   procedure Check_Absent_Images is
      Id : O.Operation_Id;
      Request_Hash : O.Request_Digest;
      Manifest_Hash : O.Manifest_Digest;
      Rejected : Boolean;
   begin
      for Kind in 1 .. 3 loop
         Rejected := False;
         begin
            case Kind is
               when 1 => Assert (False, "absent operation encoded as " & O.Image (Id));
               when 2 => Assert (False, "absent request digest encoded as " & O.Image (Request_Hash));
               when 3 => Assert (False, "absent manifest digest encoded as " & O.Image (Manifest_Hash));
            end case;
         exception
            when O.Invalid_Request => Rejected := True;
         end;
         Assert (Rejected, "absent typed identities fail before serialization");
      end loop;
   end Check_Absent_Images;

   procedure Check_Canonical_Encoding is
      Data : constant Ada.Streams.Stream_Element_Array := O.Canonical_Bytes (Base);
      Cursor : Ada.Streams.Stream_Element_Offset := Data'First;
      Expected : constant Project_Tools.Files.Name_List :=
        [To_Unbounded_String ("ada-quality-assessment-operation-v1"),
         To_Unbounded_String ("version"), To_Unbounded_String ("1"),
         To_Unbounded_String ("operation"), To_Unbounded_String ("qm:assessment:1"),
         To_Unbounded_String ("database"), To_Unbounded_String ("registry-1"),
         To_Unbounded_String ("project"), To_Unbounded_String ("17"),
         To_Unbounded_String ("project_path"), To_Unbounded_String ("/projects/alpha"),
         To_Unbounded_String ("scope"), To_Unbounded_String ("registered"),
         To_Unbounded_String ("scope_identity"), Null_Unbounded_String,
         To_Unbounded_String ("candidate_manifest_sha256"), Null_Unbounded_String,
         To_Unbounded_String ("source_fingerprint"), To_Unbounded_String ("opaque-source-v2:a"),
         To_Unbounded_String ("policy_fingerprint"), To_Unbounded_String ("policy-1"),
         To_Unbounded_String ("toolchain_fingerprint"), To_Unbounded_String ("toolchain-1"),
         To_Unbounded_String ("dependency_fingerprint"), To_Unbounded_String ("dependencies-1"),
         To_Unbounded_String ("profile_fingerprint"), To_Unbounded_String ("full-v1"),
         To_Unbounded_String ("attempt_identity"), To_Unbounded_String ("attempt-1")];
      File : Ada.Streams.Stream_IO.File_Type;
      Path : constant String := Fixture_Root & "/assessment-request.canonical";

      function Read_Frame return String is
         Count : Interfaces.Unsigned_64 := 0;
      begin
         Assert (Cursor + 7 <= Data'Last, "every canonical frame has an eight-byte length");
         for Byte in 1 .. 8 loop
            Count := Count * 256 + Interfaces.Unsigned_64 (Data (Cursor));
            Cursor := Cursor + 1;
         end loop;
         Assert (Count <= Interfaces.Unsigned_64 (Data'Last - Cursor + 1), "frame length fits the canonical bytes");
         declare
            Text : String (1 .. Natural (Count));
         begin
            for Index in Text'Range loop
               Text (Index) := Character'Val (Data (Cursor));
               Cursor := Cursor + 1;
            end loop;
            return Text;
         end;
      end Read_Frame;
   begin
      for Token of Expected loop
         Assert (Read_Frame = To_String (Token), "canonical domain, field order, values and empty fields are exact");
      end loop;
      Assert (Cursor = Data'Last + 1, "canonical encoding has no trailing bytes or unbound fields");
      Ada.Streams.Stream_IO.Create (File, Ada.Streams.Stream_IO.Out_File, Path);
      Ada.Streams.Stream_IO.Write (File, Data);
      Ada.Streams.Stream_IO.Close (File);
      declare
         Reference : constant Project_Tools.Processes.Captured_Process := Project_Tools.Processes.Capture
           ("independent SHA-256", Fixture_Root, Project_Tools.Processes.Locate_Command ("sha256sum"),
            Project_Tools.Processes.Arguments ([Project_Tools.Processes.Argument (Path)]), Quiet => True);
         Output : constant String := To_String (Reference.Output);
      begin
         Assert (Reference.Status = 0 and then Output'Length >= 64, "independent SHA-256 tool succeeds");
         Assert (O.Image (Base_Digest) = Output (Output'First .. Output'First + 63),
                 "request digest matches independent SHA-256 of the independently decoded canonical bytes");
      end;
      Ada.Directories.Delete_File (Path);
   end Check_Canonical_Encoding;
begin
   Check_Bindings;
   Check_Project_Bindings;
   Check_Identity_Parsers;
   Check_Candidate_Bindings;
   Check_Framing_Collisions;
   Check_Lifecycle;
   Check_Scope_Parsing;
   Check_Fences;
   Check_Absent_Images;
   Check_Canonical_Encoding;
end Run_Assessment_Operations_Test;
