with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

--  Source-qualified dependencies of a solved Alire crate.
package Ada_Quality.Dependency_Inventory is
   Contract : constant String := "dependency-inventory-v1";
   subtype Text is Ada.Strings.Unbounded.Unbounded_String;
   type Scope is (Production, Test, Build, Tool);
   type Resolution is (Local_Link, Git_Checkout, Release_Archive);
   type Dependency is record
      Crate, Constraint_Text, Version : Text;
      Kind : Scope;
      Direct : Boolean;
      Origin : Resolution;
      Location, Source_Identity : Text;
      Repository, Commit : Text;
   end record;
   --  Local links and Git working trees are mutable. A release archive requires a locked content digest.
   package Entries is new Ada.Containers.Vectors (Positive, Dependency);
   type Inventory is record
      Root, Crate, Source_Identity, Lock_SHA256, Manifest_SHA256 : Text;
      Context : Scope;
      Dependencies : Entries.Vector;
   end record;
   Unavailable : exception;

   function Inspect (Root : String; Context : Scope) return Inventory;
   --  Inspect one production, test, build or tool manifest and its solved lock.
   --  @param Root Canonical crate directory.
   --  @param Context Role of this manifest in the consuming project.
   --  @return Deterministic direct and indirect resolutions ordered by crate.
   --  @exception Unavailable Inconsistent, incomplete, unsupported or changing evidence.

   function Current (Value : Inventory) return Boolean;
   --  Resolve again, including all mutable local sources.
   --  @param Value Previous complete inventory.
   --  @return False on any drift or unavailable evidence.
end Ada_Quality.Dependency_Inventory;
