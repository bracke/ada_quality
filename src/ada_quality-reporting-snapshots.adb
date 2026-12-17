with Ada.Directories;
with Ada_Quality.Persistence;

package body Ada_Quality.Reporting.Snapshots is
   use Ada.Strings.Unbounded;

   function Ready (Item : Guard) return Boolean is
     (Item.Valid and then Database.Is_Open (Item.DB) and then Database.Is_Read_Only (Item.DB)
      and then Is_Open (Item.View));

   function Identity (Item : Guard) return String is
     (if Ready (Item) then Database_Identity (Item.View) else "");

   function Snapshot_Identity (Item : Guard) return String is
     (if Ready (Item) then Reporting.Snapshot_Identity (Item.View) else "");

   function Schema_Version (Item : Guard) return Natural is
     (if Ready (Item) then Supported_Schema_Version (Item.View) else 0);

   function Generation (Item : Guard) return Natural is
     (if Ready (Item) then Database.Commit_Version (Item.DB) else 0);

   function Location (Item : Guard) return String is
     (if Ready (Item) then To_String (Item.Path) else "");

   procedure Release (Item : in out Guard) is
   begin
      Item.Valid := False;
      Item.Path := Null_Unbounded_String;
      Close (Item.View);
      if Database.Is_Open (Item.DB) then Database.Close (Item.DB); end if;
   end Release;

   overriding procedure Finalize (Item : in out Guard) is
   begin
      Release (Item);
   end Finalize;

   function Hold (Path, Expected_Identity : String) return Guard is
   begin
      if Expected_Identity = "" then raise Refused with "snapshot requires an existing owner UUID"; end if;
      return Item : Guard do
         Database.Open_Read_Only (Item.DB, Ada_Quality.Persistence.Encode (Path));
         if not Database.Is_Open (Item.DB) or else not Database.Last_Operation_Succeeded (Item.DB) then
            raise Refused with "snapshot cannot hold existing state without creation, migration or recovery";
         end if;
         Open (Item.View, Path);
         if Database_Identity (Item.View) /= Expected_Identity then
            raise Refused with "snapshot owner UUID differs from the discovered identity";
         end if;
         if Item.View.External_Work_Present then
            raise Refused with "snapshot refuses active or unresolved external assessment work";
         end if;
         Item.Path := To_Unbounded_String (Ada.Directories.Full_Name (Path));
         Item.Valid := True;
      end return;
   end Hold;
end Ada_Quality.Reporting.Snapshots;
