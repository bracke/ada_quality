with Ada.Streams.Stream_IO;
with Hostkit.Fs;
with Hostkit.Metadata;
with Interfaces;

package body Ada_Quality.Candidate_Hashes is
   use type Ada.Streams.Stream_Element_Offset;
   use type Hostkit.Fs.Entry_Kind;
   use type Hostkit.Metadata.Entry_Identity;
   use type Hostkit.Metadata.Entry_Revision;
   use type Interfaces.Unsigned_64;

   procedure Frame (Hash : in out CryptoLib.Hashes.SHA256_Context; Text : String) is
      Size : constant Interfaces.Unsigned_64 := Interfaces.Unsigned_64 (Text'Length);
      Prefix : Ada.Streams.Stream_Element_Array (1 .. 8);
      Buffer : Ada.Streams.Stream_Element_Array (1 .. 4_096);
      Last : Ada.Streams.Stream_Element_Offset := 0;
   begin
      for Index in Prefix'Range loop
         Prefix (Index) := Ada.Streams.Stream_Element
           (Interfaces.Shift_Right (Size, Natural (8 - Index) * 8) and 255);
      end loop;
      CryptoLib.Hashes.Update (Hash, Prefix);
      for Byte of Text loop
         Last := Last + 1;
         Buffer (Last) := Character'Pos (Byte);
         if Last = Buffer'Last then CryptoLib.Hashes.Update (Hash, Buffer); Last := 0; end if;
      end loop;
      if Last > 0 then CryptoLib.Hashes.Update (Hash, Buffer (1 .. Last)); end if;
   end Frame;

   function Finish (Hash : in out CryptoLib.Hashes.SHA256_Context) return String is
      Bytes : constant CryptoLib.Hashes.SHA256_Digest := CryptoLib.Hashes.Finalize (Hash);
      Hex : constant String := "0123456789abcdef";
      Result : String (1 .. 64);
      Index : Positive := 1;
   begin
      for Byte of Bytes loop
         Result (Index) := Hex (Natural (Byte) / 16 + 1);
         Result (Index + 1) := Hex (Natural (Byte) mod 16 + 1);
         Index := Index + 2;
      end loop;
      return Result;
   end Finish;

   function File_Digest (Path : String; Maximum_Bytes : Positive) return String is
      package IO renames Ada.Streams.Stream_IO;
      Input : IO.File_Type;
      Hash : CryptoLib.Hashes.SHA256_Context;
      Buffer : Ada.Streams.Stream_Element_Array (1 .. 32_768);
      Last : Ada.Streams.Stream_Element_Offset;
      Count : Natural := 0;
      Before : constant Hostkit.Metadata.Entry_Revision := Hostkit.Metadata.Entry_Revision_Of (Path);
      Identity : constant Hostkit.Metadata.Entry_Identity := Hostkit.Metadata.Entry_Identity_Of (Path);
   begin
      if not Before.Available or else not Identity.Available or else Hostkit.Fs.Is_Link (Path)
        or else Hostkit.Fs.Kind_Of (Path) /= Hostkit.Fs.Ordinary_File_Entry
        or else Before.Size > Hostkit.Metadata.Identity_Field (Maximum_Bytes)
      then
         raise Constraint_Error with "unavailable, linked or oversized candidate input: " & Path;
      end if;
      CryptoLib.Hashes.Initialize_SHA256 (Hash);
      IO.Open (Input, IO.In_File, Path);
      while not IO.End_Of_File (Input) loop
         IO.Read (Input, Buffer, Last);
         if Natural (Last) > Maximum_Bytes - Count then
            raise Constraint_Error with "candidate input grew beyond its bound";
         end if;
         Count := Count + Natural (Last);
         CryptoLib.Hashes.Update (Hash, Buffer (1 .. Last));
      end loop;
      IO.Close (Input);
      if Hostkit.Metadata.Identity_Field (Count) /= Before.Size
        or else Before /= Hostkit.Metadata.Entry_Revision_Of (Path)
        or else Identity /= Hostkit.Metadata.Entry_Identity_Of (Path)
      then
         raise Constraint_Error with "candidate input changed while hashing";
      end if;
      return Finish (Hash);
   exception
      when others =>  --  AQ: audited exception boundary
         --  Close the input on every metadata or stream error; no partial hash is returned.
         if IO.Is_Open (Input) then IO.Close (Input); end if;
         raise;
   end File_Digest;
end Ada_Quality.Candidate_Hashes;
