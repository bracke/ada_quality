with Ada.Finalization;
private with Ada.Strings.Unbounded;
private with Database;

--  Producer-owned quiescence over existing, validated assessment state.
package Ada_Quality.Reporting.Snapshots is
   --  Reporting snapshots remain immutable DTOs; this separate guard retains the owner's process lock.
   Contract_Version : constant Positive := 1;
   --  Version of the state-snapshot contract.

   Refused : exception;
   --  State, identity or external-work evidence cannot establish quiescence.

   type Guard is new Ada.Finalization.Limited_Controlled with private;
   --  Noncopyable read-only hold; finalization releases its database process lock.

   function Hold (Path, Expected_Identity : String) return Guard;
   --  Hold the existing owner's shared process lock, validate its snapshot and refuse active external work.
   --  @param Path Existing assessment database; no creation, migration or recovery is allowed.
   --  @param Expected_Identity Exact previously discovered persistent UUID; empty identities are refused.
   --  @return Live guard excluding writable opens while permitting independent readers.
   --  @exception Refused Identity is missing/mismatched, a writer is active, or external work is unresolved.
   --  @exception Reporting_Error Invalid database path or unavailable evidence.
   --  @exception Schema_Error Unsupported assessment schema.
   --  @exception Integrity_Error Malformed state or recovery-required evidence.

   function Ready (Item : Guard) return Boolean;
   --  Inspect whether the guard still owns its validated read-only process hold.
   --  @param Item Producer-owned guard.
   --  @return True only while its validated owner handle remains open.

   function Identity (Item : Guard) return String;
   --  Inspect the authoritative persistent UUID, never a source-derived identity.
   --  @param Item Producer-owned guard.
   --  @return UUID while ready, otherwise empty.

   function Snapshot_Identity (Item : Guard) return String;
   --  Inspect the opaque validated reporting snapshot identity.
   --  @param Item Producer-owned guard.
   --  @return Producer snapshot identity while ready, otherwise empty.

   function Schema_Version (Item : Guard) return Natural;
   --  Inspect the validated persistent schema.
   --  @param Item Producer-owned guard.
   --  @return Schema version while ready, otherwise zero.

   function Generation (Item : Guard) return Natural;
   --  Inspect the commit generation observed by the held database handle.
   --  @param Item Producer-owned guard.
   --  @return Producer database generation while ready, otherwise zero.

   function Location (Item : Guard) return String;
   --  Inspect the canonical carrier path bound to the hold.
   --  @param Item Producer-owned guard.
   --  @return Absolute carrier path while ready, otherwise empty.

   procedure Release (Item : in out Guard);
   --  Idempotently discard the descriptor and release the owner process lock.
   --  @param Item Guard to release; authoritative state is never changed.

private
   type Guard is new Ada.Finalization.Limited_Controlled with record
      DB : Database.Handle;
      View : Session;
      Path : Ada.Strings.Unbounded.Unbounded_String;
      Valid : Boolean := False;
   end record;
   overriding procedure Finalize (Item : in out Guard);
   --  Release the process hold during ordinary scope exit and failed acquisition unwinding.
   --  @param Item Guard being finalized.
end Ada_Quality.Reporting.Snapshots;
