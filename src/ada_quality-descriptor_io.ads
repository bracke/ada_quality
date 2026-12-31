with Hostkit.Descriptors;
with System;

--  Reading and writing memory in place through Hostkit's descriptors, for
--  code that must not leave a copy of what it moves (private key material).
package Ada_Quality.Descriptor_IO is
   Failed : constant Integer := -1;

   function Read
     (Item : Hostkit.Descriptors.Descriptor; Buffer : System.Address; Length : Natural) return Integer;
   --  Read at most Length bytes into Buffer. The count read, 0 at the end of the file, or Failed.

   function Write
     (Item : Hostkit.Descriptors.Descriptor; Buffer : System.Address; Length : Natural) return Integer;
   --  Write at most Length bytes from Buffer. The count written, or Failed.

   function Close_Succeeded (Item : in out Hostkit.Descriptors.Descriptor) return Boolean;
   --  Close Item, invalidate it, and report whether what was written reached the file.
end Ada_Quality.Descriptor_IO;
