with CryptoLib.Hashes;

--  SHA-256 framing shared by candidate descriptor and executable bindings.
private package Ada_Quality.Candidate_Hashes is
   procedure Frame (Hash : in out CryptoLib.Hashes.SHA256_Context; Text : String);
   --  Frame one byte string with its unsigned eight-byte big-endian byte length.
   function Finish (Hash : in out CryptoLib.Hashes.SHA256_Context) return String;
   --  Return exactly 64 lowercase hexadecimal digits and finalize Hash.
   function File_Digest (Path : String; Maximum_Bytes : Positive) return String;
   --  Hash one bounded ordinary unlinked file with coherent identity/revision checks before and after reading.
end Ada_Quality.Candidate_Hashes;
