with Ada.Characters.Handling;
with Hostkit.Directory_Write_Access;
with Hostkit.FS;
with Hostkit.Private_Paths;
with Ada.Strings.Fixed;
with GNAT.OS_Lib;
with Project_Tools.Files;

package body Ada_Quality.Temporary_Directories is
   use Ada.Strings.Unbounded;

   Maximum_Prefix_Length : constant Positive := 48;

   protected Suffixes is
      procedure Next (Value : out Natural);
   private
      Current : Natural := 0;
   end Suffixes;

   protected body Suffixes is
      procedure Next (Value : out Natural) is
      begin
         Current := (if Current = Natural'Last then 1 else Current + 1);
         Value := Current;
      end Next;
   end Suffixes;

   function Trimmed (Value : Integer) return String is
     (Ada.Strings.Fixed.Trim (Integer'Image (Value), Ada.Strings.Both));

   function Safe_Prefix (Value : String) return String is
      Result : String := Value;
   begin
      for C of Result loop
         if not Ada.Characters.Handling.Is_Alphanumeric (C) and then C not in '-' | '_' then
            C := '-';
         end if;
      end loop;
      if Result'Length = 0 then
         return "ada-quality";
      elsif Result'Length <= Maximum_Prefix_Length then
         return Result;
      else
         return Result (Result'First .. Result'First + Maximum_Prefix_Length - 1);
      end if;
   end Safe_Prefix;

   procedure Remove_Tree (Target : String) is
      use type Hostkit.FS.Delete_Tree_Outcome;
      Permission_Denied : constant := 13;
      Outcome : constant Hostkit.FS.Delete_Tree_Outcome :=
        Hostkit.FS.Delete_Tree_No_Follow (Target);
      Error : Integer := GNAT.OS_Lib.Errno;
   begin
      if Outcome = Hostkit.FS.Tree_Delete_Unsupported then
         Project_Tools.Files.Delete_Tree (Target);
      elsif Outcome = Hostkit.FS.Tree_Delete_Failed then
         if Error = Permission_Denied and then Hostkit.Directory_Write_Access.Grant_Tree (Target) then
            if Hostkit.FS.Delete_Tree_No_Follow (Target) = Hostkit.FS.Tree_Deleted then
               return;
            end if;
            Error := GNAT.OS_Lib.Errno;
         end if;
         raise Temporary_Directory_Error with
           "could not remove private tree " & Target & ": " &
           GNAT.OS_Lib.Errno_Message (Err => Error, Default => "filesystem error");
      end if;
   end Remove_Tree;

   procedure Remove_Child (Item : Temporary_Directory; Name : String) is
   begin
      if Name = "." or else Ada.Strings.Fixed.Index (Name, "/") /= 0 then
         raise Temporary_Directory_Error with "expected a direct child";
      end if;
      Remove_Tree (Child (Item, Name));
   end Remove_Child;

   procedure Cleanup (Item : in out Temporary_Directory) is
   begin
      Item.Cleanup_Failed := True;
      if Item.Active and then Project_Tools.Files.Exists (To_String (Item.Directory)) then
         Remove_Tree (To_String (Item.Directory));
      end if;
      Item.Directory := Null_Unbounded_String;
      Item.Active := False;
      Item.Cleanup_Failed := False;
   end Cleanup;

   procedure Create (Item : in out Temporary_Directory; Prefix : String) is
      Process : constant Integer := GNAT.OS_Lib.Pid_To_Integer (GNAT.OS_Lib.Current_Process_Id);
      Suffix  : Natural;
   begin
      Cleanup (Item);
      for Attempt in 1 .. 10_000 loop
         Suffixes.Next (Suffix);
         declare
            Candidate : constant String := Project_Tools.Files.Join
              (Project_Tools.Files.Temp_Dir,
               Safe_Prefix (Prefix) & "-" & Trimmed (Process) & "-" & Trimmed (Integer (Suffix)));
         begin
            --  The directory is private from its creation; there is no
            --  interval in which another user can enter it.
            case Hostkit.Private_Paths.Create_Directory (Candidate) is
               when Hostkit.Private_Paths.Created =>
                  Item.Directory := To_Unbounded_String (Candidate);
                  Item.Active := True;
                  return;
               when Hostkit.Private_Paths.Already_Exists =>
                  null;
               when Hostkit.Private_Paths.Create_Error =>
                  raise Temporary_Directory_Error with
                    "could not create private temporary directory: " &
                    GNAT.OS_Lib.Errno_Message (Default => "filesystem error");
            end case;
         end;
      end loop;
      raise Temporary_Directory_Error with "could not allocate a unique temporary directory";
   end Create;

   function Path (Item : Temporary_Directory) return String is (To_String (Item.Directory));

   function Child (Item : Temporary_Directory; Name : String) return String is
      Component_First : Positive := Name'First;
   begin
      if not Item.Active or else Name'Length = 0 or else Name (Name'First) = '/' then
         raise Temporary_Directory_Error with "temporary child requires an active owner and a relative path";
      end if;
      for J in Name'Range loop
         if Character'Pos (Name (J)) = 0 then
            raise Temporary_Directory_Error with "temporary child path contains a null character";
         elsif Name (J) = '/' then
            if J = Component_First or else Name (Component_First .. J - 1) = ".." then
               raise Temporary_Directory_Error with "temporary child path escapes its owner";
            end if;
            Component_First := J + 1;
         end if;
      end loop;
      if Component_First > Name'Last or else Name (Component_First .. Name'Last) = ".." then
         raise Temporary_Directory_Error with "temporary child path escapes its owner";
      end if;
      return Project_Tools.Files.Join (Path (Item), Name);
   end Child;

   function Is_Active (Item : Temporary_Directory) return Boolean is (Item.Active);

   overriding procedure Finalize (Item : in out Temporary_Directory) is
   begin
      --  A second exception during unwinding would hide the explicit
      --  cleanup error behind Program_Error. Explicit retries remain valid.
      if not Item.Cleanup_Failed then
         Cleanup (Item);
      end if;
   end Finalize;
end Ada_Quality.Temporary_Directories;
