separate (Ada_Quality.Candidate_Sources)
function Decode (Doc : D.Document; Registered, Runner, Expected : String) return View is
   Value : View;
   Root : constant D.Node := Doc.Root;
   Meta : constant D.Node := Field (Doc, Root, "metadata", D.Object_Value);
   Files : constant D.Node := Field (Doc, Root, "files", D.Array_Value);
   Total : Natural := 0;

   procedure Read_Metadata is
   begin
      Require (Doc.Length (Meta) = Metadata_Keys'Length, "unknown or missing native candidate metadata");
      for Key of Metadata_Keys loop
         declare
            Data : constant String := Text (Doc, Meta, To_String (Key));
         begin
            Require (Data'Length in 1 .. 512
                     and then (for all Byte of Data => Byte >= ' ' and then Byte /= ASCII.DEL),
                     "invalid native candidate metadata value");
            Value.Native_Metadata.Append (To_Unbounded_String (Data));
         end;
      end loop;
      for Key of Text_Vectors.Vector'
        ([To_Unbounded_String ("id"), To_Unbounded_String ("binding_sha256"),
          To_Unbounded_String ("context_sha256"), To_Unbounded_String ("answer_sha256"),
          To_Unbounded_String ("invocation_sha256")])
      loop
         Require (SHA256 (Metadata (Value, To_String (Key))), "invalid native candidate SHA-256 binding");
      end loop;
      Require (Metadata (Value, "id") = Expected
               and then Metadata (Value, "selection") = "native-repository-default-v1"
               and then Metadata (Value, "file_count") = Image (Doc.Length (Files)),
               "native candidate identity, selection or file count mismatch");
   end Read_Metadata;

   procedure Read_File (Index : Positive) is
      Item : constant D.Node := Doc.Element (Files, Index);
      Entry_Value : File_Entry;
      Size : Long_Long_Integer;
      Mode : Long_Long_Integer;
   begin
      Require (Doc.Kind (Item) = D.Object_Value and then Doc.Length (Item) = 4,
               "unknown or missing native candidate file fields");
      Entry_Value.Path := To_Unbounded_String (Text (Doc, Item, "path"));
      Entry_Value.Digest := To_Unbounded_String (Text (Doc, Item, "sha256"));
      Size := Doc.As_Integer (Field (Doc, Item, "size", D.Integer_Value));
      Mode := Doc.As_Integer (Field (Doc, Item, "executable", D.Integer_Value));
      Require (Safe_Relative (To_String (Entry_Value.Path)) and then SHA256 (To_String (Entry_Value.Digest))
               and then Size in 0 .. Maximum_File and then Mode in 0 .. 8#111#
               and then (Interfaces.Unsigned_64 (Mode) and not 8#111#) = 0,
               "unsafe or malformed native candidate file entry");
      Require (Index = 1 or else Value.Files.Last_Element.Path < Entry_Value.Path,
               "native candidate files are duplicate or unsorted");
      Entry_Value.Bytes := Natural (Size);
      Entry_Value.Executable := Natural (Mode);
      Require (Entry_Value.Bytes <= 1_024 * 1_024 * 1_024 - Total, "native candidate exceeds total byte bound");
      Total := Total + Entry_Value.Bytes;
      Value.Files.Append (Entry_Value);
   end Read_File;
begin
   Require (Doc.Length (Root) = 6 and then Text (Doc, Root, "kind") = "candidate-export"
            and then Text (Doc, Root, "contract") = "native-candidate-v1",
            "unsupported native candidate response");
   Value.Registered := To_Unbounded_String (Registered);
   Value.Runner := To_Unbounded_String (Runner);
   Value.Native_Id := To_Unbounded_String (Expected);
   Value.Source := To_Unbounded_String (Text (Doc, Root, "source_root"));
   Require (Within (To_String (Value.Source), Registered), "candidate source is outside the registered project");
   Check_Path (To_String (Value.Source), Directory => True);
   Require (Doc.Length (Files) <= 10_000, "native candidate exceeds file inventory bound");
   Read_Metadata;
   for Index in 1 .. Doc.Length (Files) loop Read_File (Index); end loop;
   Value.Present := True;
   return Value;
end Decode;
