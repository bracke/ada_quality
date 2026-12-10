with Ada.Strings.Fixed;
with Ada.Strings.UTF_Encoding;
with Ada.Strings.UTF_Encoding.Wide_Wide_Strings;
with CryptoLib.Hashes;
with Ada_Quality.Types;

package body Ada_Quality.Assessment_Operations is
   use Ada.Strings.Unbounded;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_64;

   function Parse_Operation_Id (Text : String; Value : out Operation_Id) return Boolean is
   begin
      Value := (Text => Null_Unbounded_String);
      if Text'Length not in 1 .. Maximum_Operation_Id_Bytes then return False; end if;
      for Byte of Text loop
         if Byte not in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '.' | ':' | '-' | '_' then
            return False;
         end if;
      end loop;
      Value.Text := To_Unbounded_String (Text);
      return True;
   end Parse_Operation_Id;

   function Parse_Worker_Id (Text : String; Value : out Worker_Id) return Boolean is
      Parsed : Operation_Id;
   begin
      Value := (Text => Null_Unbounded_String);
      if not Parse_Operation_Id (Text, Parsed) then return False; end if;
      Value.Text := Parsed.Text;
      return True;
   end Parse_Worker_Id;

   function Is_Present (Value : Worker_Id) return Boolean is (Length (Value.Text) > 0);

   function Image (Value : Worker_Id) return String is
   begin
      if not Is_Present (Value) then raise Invalid_Request with "absent operation worker"; end if;
      return To_String (Value.Text);
   end Image;

   function Parse_Hex (Text : String; Value : out Digest_Value) return Boolean is
   begin
      Value := (Present => False, Hex => [others => '0']);
      if Text'Length /= 64 then return False; end if;
      for Byte of Text loop
         if Byte not in '0' .. '9' | 'a' .. 'f' then return False; end if;
      end loop;
      Value := (Present => True, Hex => Text);
      return True;
   end Parse_Hex;

   function Parse_Request_Digest (Text : String; Value : out Request_Digest) return Boolean is
      Parsed : Digest_Value;
      Valid  : constant Boolean := Parse_Hex (Text, Parsed);
   begin
      Value := Request_Digest (Parsed);
      return Valid;
   end Parse_Request_Digest;

   function Parse_Manifest_Digest (Text : String; Value : out Manifest_Digest) return Boolean is
      Parsed : Digest_Value;
      Valid  : constant Boolean := Parse_Hex (Text, Parsed);
   begin
      Value := Manifest_Digest (Parsed);
      return Valid;
   end Parse_Manifest_Digest;

   function Is_Present (Value : Operation_Id) return Boolean is (Length (Value.Text) > 0);
   function Is_Present (Value : Request_Digest) return Boolean is (Value.Present);
   function Is_Present (Value : Manifest_Digest) return Boolean is (Value.Present);

   function Image (Value : Operation_Id) return String is
   begin
      if not Is_Present (Value) then raise Invalid_Request with "absent operation identity"; end if;
      return To_String (Value.Text);
   end Image;

   function Image (Value : Request_Digest) return String is
   begin
      if not Value.Present then raise Invalid_Request with "absent request digest"; end if;
      return Value.Hex;
   end Image;

   function Image (Value : Manifest_Digest) return String is
   begin
      if not Value.Present then raise Invalid_Request with "absent manifest digest"; end if;
      return Value.Hex;
   end Image;

   function Image (Scope : Assessment_Scope) return String is
     (case Scope is when Registered_Source => "registered", when Candidate_Source => "candidate");

   function Parse_Scope (Text : String; Scope : out Assessment_Scope) return Boolean is
   begin
      Scope := Registered_Source;
      for Candidate in Assessment_Scope loop
         if Text = Image (Candidate) then Scope := Candidate; return True; end if;
      end loop;
      return False;
   end Parse_Scope;

   function Is_Opaque_Token (Text : String) return Boolean is
   begin
      for Byte of Text loop
         if Byte not in '!' .. '~' then return False; end if;
      end loop;
      return Text'Length > 0;
   end Is_Opaque_Token;

   function Valid_UTF8 (Text : String) return Boolean is
   begin
      declare
         Decoded : constant Wide_Wide_String := Ada.Strings.UTF_Encoding.Wide_Wide_Strings.Decode (Text);
      begin
         return Decoded'Length > 0;
      end;
   exception
      when Ada.Strings.UTF_Encoding.Encoding_Error => return False;
   end Valid_UTF8;

   function Canonical_Components (Path : String) return Boolean is
      Cursor : Positive := Path'First + 1;
   begin
      if Path'Length = 1 then return True; end if;
      if Path (Path'Last) = '/' then return False; end if;
      while Cursor <= Path'Last loop
         declare
            Stop : Natural := Ada.Strings.Fixed.Index (Path, "/", From => Cursor);
         begin
            if Stop = 0 then Stop := Path'Last + 1; end if;
            if Path (Cursor .. Stop - 1) in "" | "." | ".." then return False; end if;
            Cursor := Stop + 1;
         end;
      end loop;
      return True;
   end Canonical_Components;

   function Valid_Project_Path (Path : String) return Boolean is
   begin
      if Path'Length = 0 or else Path (Path'First) /= '/' then return False; end if;
      for Byte of Path loop
         if Character'Pos (Byte) < 32 or else Byte = ASCII.DEL then return False; end if;
      end loop;
      return Canonical_Components (Path) and then Valid_UTF8 (Path);
   end Valid_Project_Path;

   type Named_Binding is record
      Field : Request_Field;
      Value : Unbounded_String;
   end record;
   type Binding_Array is array (Positive range <>) of Named_Binding;

   function Is_Policy_Image (Text : String) return Boolean is
   begin
      --  Policy.Fingerprint is the owner's unsigned decimal 'Image, including its leading blank.
      --  Preserve those exact bytes; trimming them would bind a different identity from Checks.Assess.
      if Text'Length not in 2 .. 21 or else Text (Text'First) /= ' ' then return False; end if;
      declare
         Value : constant Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Value (Text);
      begin
         return Interfaces.Unsigned_64'Image (Value) = Text;
      end;
   exception
      when Constraint_Error => return False;
   end Is_Policy_Image;

   function Valid_Binding (Binding : Named_Binding) return Boolean is
     (Is_Opaque_Token (To_String (Binding.Value))
      or else (Binding.Field = Policy_Field and then Is_Policy_Image (To_String (Binding.Value))));

   function Validate_Bindings (Request : Assessment_Request) return Validation_Result is
      Bindings : constant Binding_Array :=
        [(Database_Field, Request.Database_Identity),
         (Source_Field, Request.Source_Fingerprint),
         (Policy_Field, Request.Policy_Fingerprint),
         (Toolchain_Field, Request.Toolchain_Fingerprint),
         (Dependency_Field, Request.Dependency_Fingerprint),
         (Profile_Field, Request.Profile_Fingerprint),
         (Attempt_Field, Request.Attempt_Identity)];
   begin
      for Binding of Bindings loop
         if Length (Binding.Value) = 0 then
            return (Missing_Identity, Binding.Field);
         elsif Length (Binding.Value) > Maximum_Binding_Bytes then
            return (Oversized_Identity, Binding.Field);
         elsif not Valid_Binding (Binding) then
            return (Invalid_Identity, Binding.Field);
         end if;
      end loop;
      if Request.Toolchain_Fingerprint = Ada_Quality.Types.Unavailable_Toolchain_Fingerprint then
         return (Missing_Identity, Toolchain_Field);
      end if;
      return (Valid_Request, No_Field);
   end Validate_Bindings;

   function Validate_Scope (Request : Assessment_Request) return Validation_Result is
   begin
      case Request.Scope is
         when Registered_Source =>
            if Length (Request.Scope_Identity) > 0 then return (Invalid_Identity, Scope_Identity_Field); end if;
            if Is_Present (Request.Candidate_Manifest) then return (Invalid_Identity, Manifest_Field); end if;
         when Candidate_Source =>
            if Length (Request.Scope_Identity) = 0 then return (Missing_Identity, Scope_Identity_Field); end if;
            if Length (Request.Scope_Identity) > Maximum_Binding_Bytes then
               return (Oversized_Identity, Scope_Identity_Field);
            end if;
            if not Is_Opaque_Token (To_String (Request.Scope_Identity)) then
               return (Invalid_Identity, Scope_Identity_Field);
            end if;
            if not Is_Present (Request.Candidate_Manifest) then return (Missing_Identity, Manifest_Field); end if;
      end case;
      return (Valid_Request, No_Field);
   end Validate_Scope;

   function Validate (Request : Assessment_Request) return Validation_Result is
      Bound : Validation_Result;
   begin
      if Request.Version /= Contract_Version then return (Unsupported_Version, Version_Field); end if;
      if not Is_Present (Request.Operation) then return (Missing_Identity, Operation_Field); end if;
      if Request.Project = 0 then return (Missing_Identity, Project_Field); end if;
      if Length (Request.Project_Path) = 0 then return (Missing_Identity, Project_Path_Field); end if;
      if Length (Request.Project_Path) > Maximum_Project_Path_Bytes then
         return (Oversized_Identity, Project_Path_Field);
      end if;
      if not Valid_Project_Path (To_String (Request.Project_Path)) then
         return (Invalid_Identity, Project_Path_Field);
      end if;
      Bound := Validate_Bindings (Request);
      if Bound.Code /= Valid_Request then return Bound; end if;
      return Validate_Scope (Request);
   end Validate;

   type Encoded_Field is record
      Name, Value : Unbounded_String;
   end record;
   type Field_Array is array (Positive range <>) of Encoded_Field;

   function Canonical_Bytes (Request : Assessment_Request) return Ada.Streams.Stream_Element_Array is
      function Field (Name, Value : String) return Encoded_Field is
        (To_Unbounded_String (Name), To_Unbounded_String (Value));
      function Number (Value : Natural) return String is
        (Ada.Strings.Fixed.Trim (Value'Image, Ada.Strings.Both));
   begin
      if Validate (Request).Code /= Valid_Request then
         raise Invalid_Request with "incomplete assessment request";
      end if;
      declare
         Fields : constant Field_Array :=
           [Field ("version", Number (Request.Version)),
            Field ("operation", Image (Request.Operation)),
            Field ("database", To_String (Request.Database_Identity)),
            Field ("project", Number (Natural (Request.Project))),
            Field ("project_path", To_String (Request.Project_Path)),
            Field ("scope", Image (Request.Scope)),
            Field ("scope_identity", To_String (Request.Scope_Identity)),
            Field ("candidate_manifest_sha256",
                   (if Is_Present (Request.Candidate_Manifest) then Image (Request.Candidate_Manifest) else "")),
            Field ("source_fingerprint", To_String (Request.Source_Fingerprint)),
            Field ("policy_fingerprint", To_String (Request.Policy_Fingerprint)),
            Field ("toolchain_fingerprint", To_String (Request.Toolchain_Fingerprint)),
            Field ("dependency_fingerprint", To_String (Request.Dependency_Fingerprint)),
            Field ("profile_fingerprint", To_String (Request.Profile_Fingerprint)),
            Field ("attempt_identity", To_String (Request.Attempt_Identity))];
         Size : Natural := 8 + Canonical_Domain'Length;
      begin
         for Item of Fields loop Size := Size + 16 + Length (Item.Name) + Length (Item.Value); end loop;
         declare
            Data : Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (Size));
            Cursor : Ada.Streams.Stream_Element_Offset := Data'First;

            procedure Append (Text : String) is
               Count : constant Interfaces.Unsigned_64 := Interfaces.Unsigned_64 (Text'Length);
            begin
               for Shift in reverse 0 .. 7 loop
                  Data (Cursor) := Ada.Streams.Stream_Element (Interfaces.Shift_Right (Count, Shift * 8) and 255);
                  Cursor := Cursor + 1;
               end loop;
               for Byte of Text loop
                  Data (Cursor) := Ada.Streams.Stream_Element (Character'Pos (Byte));
                  Cursor := Cursor + 1;
               end loop;
            end Append;
         begin
            Append (Canonical_Domain);
            for Item of Fields loop Append (To_String (Item.Name)); Append (To_String (Item.Value)); end loop;
            return Data;
         end;
      end;
   end Canonical_Bytes;

   function Digest (Request : Assessment_Request) return Request_Digest is
      Bytes : constant CryptoLib.Hashes.SHA256_Digest := CryptoLib.Hashes.SHA256 (Canonical_Bytes (Request));
      Result : Request_Digest := (Present => True, Hex => [others => '0']);
      Hex : constant String := "0123456789abcdef";
      Cursor : Positive := 1;
   begin
      for Byte of Bytes loop
         Result.Hex (Cursor) := Hex (Natural (Byte) / 16 + 1);
         Result.Hex (Cursor + 1) := Hex (Natural (Byte) mod 16 + 1);
         Cursor := Cursor + 2;
      end loop;
      return Result;
   end Digest;

   function Image (State : Operation_State) return String is
   begin
      case State is
         when Prepared => return "prepared";
         when Running => return "running";
         when Recovering => return "recovering";
         when Completed => return "completed";
         when Failed => return "failed";
         when Interrupted => return "interrupted";
         when Cancelled => return "cancelled";
      end case;
   end Image;

   function Parse_State (Text : String; State : out Operation_State) return Boolean is
   begin
      State := Prepared;
      for Candidate in Operation_State loop
         if Text = Image (Candidate) then State := Candidate; return True; end if;
      end loop;
      return False;
   end Parse_State;

   function Is_Terminal (State : Operation_State) return Boolean is (State in Completed | Failed | Cancelled);

   function Transition_Allowed (From, Into : Operation_State) return Boolean is
   begin
      case From is
         when Prepared => return Into in Running | Cancelled;
         when Running => return Into in Completed | Failed | Interrupted | Cancelled;
         when Interrupted => return Into in Recovering | Cancelled;
         when Recovering => return Into in Running | Completed | Failed | Interrupted | Cancelled;
         when Completed | Failed | Cancelled => return False;
      end case;
   end Transition_Allowed;

   function Is_Current_Fence (Current, Presented : Fencing_Token) return Boolean is
     (Current /= 0 and then Current = Presented);

   function Next_Fence (Previous : Fencing_Token) return Fencing_Token is
   begin
      if Previous = Fencing_Token'Last then raise Invalid_Request with "assessment fence exhausted"; end if;
      return Previous + 1;
   end Next_Fence;
end Ada_Quality.Assessment_Operations;
