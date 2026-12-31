separate (Ada_Quality.Artifact_Signing)
procedure Verify_Trusted (Artifact, Store : String) is
   Info : constant Signature_Info := Inspect (Artifact);
   Id   : constant String := To_String (Info.Key);
   Directory_FD : Hostkit.Descriptors.Descriptor := Hostkit.Descriptors.Invalid;
   Key_FD : Hostkit.Descriptors.Descriptor := Hostkit.Descriptors.Invalid;
   Kind : Hostkit.Held_Entries.Entry_Kind;
begin
   if not Valid_Key_Id (Id) then
      raise Signing_Error with "artifact signature has no valid trusted key identity";
   end if;
   Require_Trust_Store (Store);
   Directory_FD := Open_Store (Store);
   if not Hostkit.Held_Entries.Open_In (Directory_FD, Id & ".pub", Key_FD, Kind)
     or else Kind /= Hostkit.Held_Entries.Regular_File
   then
      raise Signing_Error with "trusted public key not found: " & Id;
   end if;
   declare
      Public_Content : constant String := Read_Descriptor (Key_FD, "trusted public key");
   begin
      if Content_Value (Public_Content, "format") /= Public_Format then
         raise Signing_Error with "unsupported trusted public key format: " & Id;
      end if;
      if not Close_Succeeded (Key_FD) then
         raise Signing_Error with "cannot close trusted public key: " & Id;
      end if;
      Verify_Content (Artifact, Public_Content);
   end;
   if not Close_Succeeded (Directory_FD) then
      raise Signing_Error with "cannot close trust store securely: " & Store;
   end if;
exception
   when others =>
      Close (Key_FD);
      Close (Directory_FD);
      raise;
end Verify_Trusted;
