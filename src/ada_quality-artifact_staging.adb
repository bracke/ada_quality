with Ada.Directories;
with Ada.Exceptions;
with Hostkit.Descriptors;
with Hostkit.Directory_Listing;
with Hostkit.Held_Entries;
with Hostkit.Private_Paths;
with Ada_Quality.Artifact_Signing;
with Ada_Quality.Descriptor_IO;
with Ada_Quality.Resource_Limits;
with Project_Tools.Files;

package body Ada_Quality.Artifact_Staging is
   use Ada_Quality.Descriptor_IO;
   use Hostkit.Descriptors;
   use type Hostkit.Held_Entries.Entry_Kind;
   use type Hostkit.Private_Paths.Create_Outcome;

   procedure Copy (Source, Destination : String) is
      Entries     : Natural := 0;
      Total_Bytes : Long_Long_Integer := 0;

      procedure Count_Entry is
      begin
         Entries := Entries + 1;
         if Entries > Ada_Quality.Resource_Limits.Maximum_Project_Files then
            raise Ada_Quality.Artifact_Signing.Signing_Error with
              "artifact exceeds secure staging entry limit: " & Source;
         end if;
      end Count_Entry;

      procedure Copy_File
        (Source_FD : Hostkit.Descriptors.Descriptor; Into, Display_Path : String;
         Maximum_Bytes : Positive :=
           Ada_Quality.Resource_Limits.Maximum_Staging_File_Bytes)
      is
         Destination_FD : Hostkit.Descriptors.Descriptor := Hostkit.Descriptors.Invalid;
         Buffer : String (1 .. 65_536);
         File_Bytes : Long_Long_Integer := 0;
         Created : Boolean := False;
      begin
         if Hostkit.Private_Paths.Create_File (Into, Destination_FD) /= Hostkit.Private_Paths.Created then
            raise Ada_Quality.Artifact_Signing.Signing_Error with
              "cannot create staged artifact file: " & Into;
         end if;
         Created := True;
         loop
            declare
               Count : constant Integer := Read
                 (Source_FD, Buffer (Buffer'First)'Address,
                  Buffer'Length);
            begin
               if Count < 0 then
                  raise Ada_Quality.Artifact_Signing.Signing_Error with
                    "cannot read artifact file while staging: " & Display_Path;
               elsif Count = 0 then
                  exit;
               end if;
               File_Bytes := File_Bytes + Long_Long_Integer (Count);
               Total_Bytes := Total_Bytes + Long_Long_Integer (Count);
               if File_Bytes > Long_Long_Integer (Maximum_Bytes) or else
                 Total_Bytes > Ada_Quality.Resource_Limits.Maximum_Staging_Aggregate_Bytes
               then
                  raise Ada_Quality.Artifact_Signing.Signing_Error with
                    "artifact exceeds secure staging byte limits: " & Source;
               end if;
               declare
                  Written : Natural := 0;
                  Length  : constant Natural := Count;
               begin
                  while Written < Length loop
                     declare
                        Amount : constant Integer := Write
                          (Destination_FD, Buffer (Buffer'First + Written)'Address,
                           Length - Written);
                     begin
                        if Amount <= 0 then
                           raise Ada_Quality.Artifact_Signing.Signing_Error with
                             "cannot write staged artifact file: " & Into;
                        end if;
                        Written := Written + Amount;
                     end;
                  end loop;
               end;
            end;
         end loop;
         if not Close_Succeeded (Destination_FD) then
            raise Ada_Quality.Artifact_Signing.Signing_Error with
              "cannot complete staged artifact file: " & Into;
         end if;
      exception
         when others =>
            Close (Destination_FD);
            if Created then
               Project_Tools.Files.Delete_File_If_Present (Into);
            end if;
            raise;
      end Copy_File;

      procedure Copy_Directory
        (Source_FD : Hostkit.Descriptors.Descriptor; Into, Display_Path : String;
         Depth : Positive)
      is
         Entries : Hostkit.Directory_Listing.Entry_Vectors.Vector;
      begin
         if Depth > Ada_Quality.Resource_Limits.Maximum_Tree_Depth then
            raise Ada_Quality.Artifact_Signing.Signing_Error with
              "artifact exceeds secure staging depth: " & Display_Path;
         end if;
         Ada.Directories.Create_Directory (Into);
         if not Hostkit.Directory_Listing.List (Source_FD, Entries) then
            raise Ada_Quality.Artifact_Signing.Signing_Error with
              "cannot enumerate staged artifact directory: " & Display_Path;
         end if;
         for Item of Entries loop
            Count_Entry;
            declare
               Child_FD    : Hostkit.Descriptors.Descriptor := Hostkit.Descriptors.Invalid;
               Kind        : Hostkit.Held_Entries.Entry_Kind;
               Child_Path  : constant String := Project_Tools.Files.Join (Display_Path, Item.Name);
               Target_Path : constant String := Project_Tools.Files.Join (Into, Item.Name);
            begin
               if not Hostkit.Held_Entries.Open_In (Source_FD, Item.Name, Child_FD, Kind) then
                  raise Ada_Quality.Artifact_Signing.Signing_Error with
                    "artifact entry changed or is unsafe: " & Child_Path;
               end if;
               case Kind is
                  when Hostkit.Held_Entries.Directory =>
                     Copy_Directory (Child_FD, Target_Path, Child_Path, Depth + 1);
                  when Hostkit.Held_Entries.Regular_File =>
                     Copy_File (Child_FD, Target_Path, Child_Path);
                  when Hostkit.Held_Entries.Other_Entry =>
                     raise Ada_Quality.Artifact_Signing.Signing_Error with
                       "artifact staging refuses special files: " & Child_Path;
               end case;
               Close (Child_FD);
            exception
               when others =>
                  Close (Child_FD);
                  raise;
            end;
         end loop;
      end Copy_Directory;

      procedure Copy_Path (From, Into : String) is
         Descriptor : Hostkit.Descriptors.Descriptor := Hostkit.Descriptors.Invalid;
         Kind       : Hostkit.Held_Entries.Entry_Kind;
      begin
         if not Hostkit.Held_Entries.Open (From, Descriptor, Kind) then
            raise Ada_Quality.Artifact_Signing.Signing_Error with
              "artifact path is missing, linked, or unsafe: " & From;
         end if;
         Count_Entry;
         if Kind = Hostkit.Held_Entries.Regular_File then
            Copy_File
              (Descriptor, Into, From,
               Ada_Quality.Resource_Limits.Maximum_Security_Metadata_Bytes);
         else
            raise Ada_Quality.Artifact_Signing.Signing_Error with
              "artifact staging accepts only ordinary files and directories: " & From;
         end if;
         Close (Descriptor);
      exception
         when others =>
            Close (Descriptor);
            raise;
      end Copy_Path;

      procedure Remove_Partial_Destination is
      begin
         if Project_Tools.Files.Directory_Exists (Destination) then
            Project_Tools.Files.Delete_Tree (Destination);
         else
            Project_Tools.Files.Delete_File_If_Present (Destination);
         end if;
      end Remove_Partial_Destination;
   begin
      if Project_Tools.Files.Exists (Destination) then
         raise Ada_Quality.Artifact_Signing.Signing_Error with
           "artifact staging destination already exists: " & Destination;
      end if;
      declare
         Source_FD : Hostkit.Descriptors.Descriptor := Hostkit.Descriptors.Invalid;
         Kind      : Hostkit.Held_Entries.Entry_Kind;
      begin
         if not Hostkit.Held_Entries.Open (Source, Source_FD, Kind) then
            raise Ada_Quality.Artifact_Signing.Signing_Error with
              "artifact not found or unsafe: " & Source;
         end if;
         Count_Entry;
         if Kind = Hostkit.Held_Entries.Directory then
            Copy_Directory (Source_FD, Destination, Source, 1);
         elsif Kind = Hostkit.Held_Entries.Regular_File then
            if Project_Tools.Files.Exists (Destination & ".sig") then
               raise Ada_Quality.Artifact_Signing.Signing_Error with
                 "artifact staging destination already exists: " & Destination & ".sig";
            end if;
            Copy_File (Source_FD, Destination, Source);
            Copy_Path
              (Source & ".sig", Destination & ".sig");
         else
            raise Ada_Quality.Artifact_Signing.Signing_Error with
              "artifact staging refuses special files: " & Source;
         end if;
         Close (Source_FD);
      exception
         when Original : others =>
            Close (Source_FD);
            begin
               Remove_Partial_Destination;
            exception
               when Cleanup : others =>
                  raise Ada_Quality.Artifact_Signing.Signing_Error with
                    "artifact staging failed: " & Ada.Exceptions.Exception_Message (Original) &
                    "; partial destination cleanup failed: " &
                    Ada.Exceptions.Exception_Message (Cleanup);
            end;
            raise;
      end;
   end Copy;
end Ada_Quality.Artifact_Staging;
