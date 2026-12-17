with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada_Quality.Bounded_Files;
with Ada_Quality.Checks;
with Ada_Quality.Project_Inventory;
with Ada_Quality.Resource_Limits;
with GNAT.OS_Lib;
with GNAT.SHA256;
with Hostkit.Directory_Listing;
with Hostkit.Fs;
with Hostkit.Metadata;
with Hostkit.Process;
with Tomllib.Documents;
with Tomllib.Errors;
with Tomllib.Parsers;

package body Ada_Quality.Dependency_Inventory is
   package D renames Tomllib.Documents;
   package FS renames Hostkit.Fs;
   package L renames Hostkit.Directory_Listing;
   package Names is new Ada.Containers.Indefinite_Ordered_Sets (String);
   use type L.Entry_Kind;
   use type Checks.Dependency_Evidence_Status;
   use type D.Value_Kind;
   use type Ada.Directories.File_Kind;

   function U (S : String) return Text renames To_Unbounded_String;
   function Earlier (Left, Right : Dependency) return Boolean is (Left.Crate < Right.Crate);
   package Ordering is new Entries.Generic_Sorting (Earlier);

   procedure Require (Condition : Boolean; Detail : String) is
   begin
      if not Condition then raise Unavailable with Detail; end if;
   end Require;

   function Field (Doc : D.Document; Node : D.Node; Key : String) return String is
      Value : constant String := Doc.As_String (Doc.Value (Node, Key));
   begin
      Require (Value'Length in 1 .. 4_096 and then (for all C of Value => C >= ' '), "invalid " & Key);
      return Value;
   end Field;

   procedure Parse (Content : String; Doc : in out D.Document) is
      Error : Tomllib.Errors.Error_Info;
   begin
      Tomllib.Parsers.Parse (Content, Doc, Error, (Max_Depth => 32, Max_Length => Resource_Limits.Maximum_File_Bytes));
      Require (not Tomllib.Errors.Failed (Error), "invalid dependency TOML");
   end Parse;

   function Archive (Doc : D.Document; Origin : D.Node) return Text is
      Digests : constant D.Node := Doc.Value (Origin, "hashes");
      Selected : Text;
      Seen : Names.Set;
   begin
      Require (Doc.Kind (Digests) = D.Array_Value and then Doc.Length (Digests) in 1 .. 2, "missing archive hash");
      for I in 1 .. Doc.Length (Digests) loop
         declare
            Hash : constant String := Doc.As_String (Doc.Element (Digests, I));
         begin
            Require (((Hash'Length = 71 and then Hash (1 .. 7) = "sha256:")
                      or else (Hash'Length = 135 and then Hash (1 .. 7) = "sha512:"))
                     and then (for all C of Hash (8 .. Hash'Last) => C in '0' .. '9' | 'a' .. 'f')
                     and then not Seen.Contains (Hash (1 .. 7)), "invalid archive digest");
            Seen.Insert (Hash (1 .. 7));
            if Hash'Length > Length (Selected) then Selected := U (Hash); end if;
         end;
      end loop;
      return Selected;
   end Archive;

   function Resolve (Root : String; Context : Scope) return Inventory is
      Result : Inventory;
      Manifest, Lock : D.Document;
      States : D.Node;
      Known : Names.Set;
      Bytes, Count : Natural := 0;

      function Read (Path : String) return String is
      begin
         Require (FS.Canonical_Path (Path) = Path and then Ada.Directories.Kind (Path) = Ada.Directories.Ordinary_File,
                  "missing or aliased input: " & Path);
         return Content : constant String := Bounded_Files.Read
           (Path, Natural'Min (Resource_Limits.Maximum_File_Bytes, Resource_Limits.Maximum_Aggregate_Bytes - Bytes))
         do
            Bytes := Bytes + Content'Length;
         end return;
      end Read;

      function Source (Base : String) return Text is
         Hash : GNAT.SHA256.Context := GNAT.SHA256.Initial_Context;
         Files : Names.Set;
         procedure Walk (Prefix : String; Depth : Natural) is
            Children : L.Entry_Vectors.Vector;
         begin
            Require (Depth <= Resource_Limits.Maximum_Tree_Depth and then L.List (Base & Prefix, Children),
                     "incomplete local source");
            for Child of Children loop
               declare
                  Name : constant String := Prefix & "/" & Child.Name;
               begin
                  Require (Count < Resource_Limits.Maximum_Project_Files, "dependency input limit");
                  Count := Count + 1;
                  if Child.Kind = L.Directory then
                     if not Project_Inventory.Is_Excluded_Source_Directory (Child.Name) then
                        Walk (Name, Depth + 1);
                     end if;
                  else
                     Require (Child.Kind = L.Regular_File, "unsafe source member: " & Name);
                     if not Project_Inventory.Is_Generated_File (Base, Base & Name) then Files.Insert (Name); end if;
                  end if;
               end;
            end loop;
         end Walk;
         procedure Frame (Value : String) is
         begin
            GNAT.SHA256.Update (Hash, Value'Length'Image & ":" & Value);
         end Frame;
      begin
         Frame (Contract);
         Frame (Base);
         Walk ("", 0);
         Require (Files.Contains ("/alire.toml"), "missing crate manifest");
         for Name of Files loop
            Frame (Name);
            declare
               Available : Boolean;
               Mode : constant Natural := Hostkit.Metadata.File_Permission_Bits (Base & Name, Available);
            begin
               Require (Available, "unavailable file mode");
               Frame (Natural'Image (Mode mod 2 + 8 * ((Mode / 8) mod 2) + 64 * ((Mode / 64) mod 2)));
            end;
            Frame (Read (Base & Name));
         end loop;
         return U ("sha256:" & GNAT.SHA256.Digest (Hash));
      end Source;

      function Local_Path (Path : String) return String is
         Base : constant String := GNAT.OS_Lib.Normalize_Pathname (Path, Directory => Root, Resolve_Links => False);
         Raw : constant String := (if Path (Path'First) = '/' then Path else Root & "/" & Path);
      begin
         Require (Base'Length > 1 and then Base /= Root and then FS.Canonical_Path (Base) = Base
                  and then FS.Canonical_Path (Raw) = Base,
                  "unsafe or missing local resolution");
         return Base;
      end Local_Path;

      procedure Add (State : D.Node) is
         Name : constant String := Field (Lock, State, "crate");
         Method : constant String := Field (Lock, State, "fulfilment");
         Relation : constant String := Field (Lock, State, "transitivity");
         Item : Dependency;
      begin
         Require (not Known.Contains (Name) and then Relation in "direct" | "indirect", "ambiguous lock state");
         Known.Insert (Name);
         Item.Crate := U (Name);
         Item.Constraint_Text := U (Field (Lock, State, "versions"));
         Item.Direct := Relation = "direct";
         Item.Kind := (if Name in "gnat" | "gnat_native" | "gprbuild" then Tool else Context);
         if Method = "linked" then
            declare
               Link : constant D.Node := Lock.Value (State, "link");
               Base : constant String := Local_Path (Field (Lock, Link, "path"));
               Local : D.Document;
            begin
               Require (not Lock.Has (State, "release"), "conflicting local origin");
               Parse (Read (Base & "/alire.toml"), Local);
               Require (Field (Local, Local.Root, "name") = Name, "linked crate identity mismatch");
               Item.Version := U (Field (Local, Local.Root, "version"));
               Item.Origin := Local_Link;
               Item.Location := U (Base);
               if Lock.Has (Link, "commit") or else Lock.Has (Link, "url") then
                  declare
                     Revision : constant String := Field (Lock, Link, "commit");
                  begin
                     Require (Revision'Length in 40 | 64
                              and then (for all C of Revision => C in 'a' .. 'f' | '0' .. '9')
                              and then Read (Base & "/.git/HEAD") = Revision & ASCII.LF,
                              "unverified detached pin");
                     declare
                        Reply : constant Hostkit.Process.Process_Outcome := Hostkit.Process.Run_Captured
                          ("/usr/bin/env",
                           [U ("-i"), U ("PATH=/usr/bin:/bin"), U ("GIT_CONFIG_NOSYSTEM=1"),
                            U ("GIT_CONFIG_GLOBAL=/dev/null"), U ("GIT_NO_LAZY_FETCH=1"), U ("GIT_ALLOW_PROTOCOL="),
                            U ("GIT_NO_REPLACE_OBJECTS=1"), U ("/usr/bin/git"), U ("--git-dir=" & Base & "/.git"),
                            U ("cat-file"), U ("-e"), U (Revision & "^{commit}")],
                           Working_Directory => Base, Timeout_Ms => 10_000);
                     begin
                        Require (Reply.Started and then not Reply.Timed_Out and then Reply.Exit_Status = 0,
                                 "missing Git commit object");
                     end;
                     Item.Repository := U (Field (Lock, Link, "url"));
                     Item.Commit := U (Revision);
                     Item.Origin := Git_Checkout;
                  end;
               end if;
               Item.Source_Identity := Source (Base);
            end;
         elsif Method = "solved" then
            declare
               Release : constant D.Node := Lock.Value (State, "release");
               Origin : constant D.Node := Lock.Value (Release, "origin");
            begin
               Require (not Lock.Has (State, "link") and then Field (Lock, Release, "name") = Name,
                        "release identity mismatch");
               Item.Version := U (Field (Lock, Release, "version"));
               Item.Origin := Release_Archive;
               Item.Location := U (Field (Lock, Origin, "url"));
               Item.Source_Identity := Archive (Lock, Origin);
            end;
         else
            raise Unavailable with "unknown dependency fulfilment";
         end if;
         declare
            Constraint_Text : constant String := To_String (Item.Constraint_Text);
         begin
            if Constraint_Text (1) = '=' then
               Require (Item.Version = Constraint_Text (2 .. Constraint_Text'Last), "exact version mismatch");
            end if;
         end;
         Result.Dependencies.Append (Item);
      end Add;

      procedure Check_Requirements is
         Groups : constant D.Node := Manifest.Find ("depends-on");
         Seen : Names.Set;
      begin
         if not D.Is_Present (Groups) then return; end if;
         Require (Manifest.Kind (Groups) = D.Array_Value, "unsupported dependency declaration");
         for Group_Index in 1 .. Manifest.Length (Groups) loop
            declare
               Group : constant D.Node := Manifest.Element (Groups, Group_Index);
            begin
               Require (Manifest.Kind (Group) = D.Table_Value and then Manifest.Length (Group) > 0,
                        "empty dependency declaration");
               for J in 1 .. Manifest.Length (Group) loop
                  declare
                     Name : constant String := Manifest.Name (Group, J);
                     Constraint_Text : constant String := Field (Manifest, Group, Name);
                  begin
                     Require (not Seen.Contains (Name) and then
                              (for some Item of Result.Dependencies =>
                                 Item.Direct and then Item.Crate = Name
                                 and then Item.Constraint_Text = Constraint_Text),
                              "missing or mismatched direct requirement");
                     Seen.Insert (Name);
                  end;
               end loop;
            end;
         end loop;
      end Check_Requirements;

      procedure Check_Pins is
         Pins : constant D.Node := Manifest.Find ("pins");
         Seen : Names.Set;
      begin
         if not D.Is_Present (Pins) then return; end if;
         Require (Manifest.Kind (Pins) = D.Array_Value, "invalid pins");
         for I in 1 .. Manifest.Length (Pins) loop
            declare
               Pin : constant D.Node := Manifest.Element (Pins, I);
            begin
               Require (Manifest.Kind (Pin) = D.Table_Value and then Manifest.Length (Pin) > 0, "empty pin");
               for J in 1 .. Manifest.Length (Pin) loop
                  declare
                     Name : constant String := Manifest.Name (Pin, J);
                     Value : constant D.Node := Manifest.Value (Pin, Name);
                     function Matches (Item : Dependency) return Boolean is
                       (Item.Crate = Name and then
                          (case Item.Origin is
                              when Local_Link =>
                                 Manifest.Length (Value) = 1 and then
                                   Item.Location = Local_Path (Field (Manifest, Value, "path")),
                              when Git_Checkout =>
                                 Manifest.Length (Value) = 2 and then
                                   Item.Repository = Field (Manifest, Value, "url") and then
                                   Item.Commit = Field (Manifest, Value, "commit"),
                              when Release_Archive => False));
                  begin
                     Require (not Seen.Contains (Name)
                              and then (for some Item of Result.Dependencies => Matches (Item)),
                              "stale or ambiguous manifest pin");
                     Seen.Insert (Name);
                  end;
               end loop;
            end;
         end loop;
      end Check_Pins;
   begin
      Require (Root'Length > 1 and then FS.Canonical_Path (Root) = Root, "invalid project root");
      declare
         Input : constant String := Read (Root & "/alire.toml");
         Solution : constant String := Read (Root & "/alire/alire.lock");
      begin
         Parse (Input, Manifest);
         Parse (Solution, Lock);
         States := Lock.Find ("solution.state");
         Require (Lock.As_Boolean (Lock.Find ("solution.context.solved"))
                  and then (not D.Is_Present (States) or else
                              (Lock.Kind (States) = D.Array_Value and then Lock.Length (States) <= 1_024))
                  and then Checks.Dependency_Consistency (Input, Solution) = Checks.Dependency_Consistent,
                  "unsolved or inconsistent dependencies");
         Result.Manifest_SHA256 := U (GNAT.SHA256.Digest (Input));
         Result.Lock_SHA256 := U (GNAT.SHA256.Digest (Solution));
      end;
      Result.Root := U (Root);
      Result.Crate := U (Field (Manifest, Manifest.Root, "name"));
      Result.Context := Context;
      Result.Source_Identity := Source (Root);
      if D.Is_Present (States) then
         for I in 1 .. Lock.Length (States) loop
            Add (Lock.Element (States, I));
         end loop;
      end if;
      Check_Requirements;
      Check_Pins;
      Ordering.Sort (Result.Dependencies);
      return Result;
   exception
      when Unavailable => raise;
      when others =>  --  AQ: audited exception boundary
         raise Unavailable with "unavailable or malformed dependency evidence";
   end Resolve;

   function Inspect (Root : String; Context : Scope) return Inventory is
      Value : constant Inventory := Resolve (Root, Context);
   begin
      Require (Value = Resolve (Root, Context), "dependency inputs changed during inspection");
      return Value;
   end Inspect;

   function Current (Value : Inventory) return Boolean is
   begin
      return Value = Inspect (To_String (Value.Root), Value.Context);
   exception
      when Unavailable => return False;
   end Current;
end Ada_Quality.Dependency_Inventory;
