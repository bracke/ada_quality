with Ada.Streams;

package body Ada_Quality.Descriptor_IO is
   use type Hostkit.Descriptors.Transfer_Outcome;

   function Read
     (Item : Hostkit.Descriptors.Descriptor; Buffer : System.Address; Length : Natural) return Integer
   is
      Bytes   : Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (Length))
      with Import, Address => Buffer;
      Last    : Ada.Streams.Stream_Element_Offset := 0;
      Outcome : Hostkit.Descriptors.Transfer_Outcome;
   begin
      loop
         Outcome := Hostkit.Descriptors.Read (Item, Bytes, Last);
         exit when Outcome /= Hostkit.Descriptors.Transfer_Interrupted;
      end loop;
      return
        (case Outcome is
            when Hostkit.Descriptors.Transfer_Ok          => Integer (Last),
            when Hostkit.Descriptors.Transfer_End_Of_File => 0,
            when others                                   => Failed);
   end Read;

   function Write
     (Item : Hostkit.Descriptors.Descriptor; Buffer : System.Address; Length : Natural) return Integer
   is
      Bytes   : constant Ada.Streams.Stream_Element_Array (1 .. Ada.Streams.Stream_Element_Offset (Length))
      with Import, Address => Buffer;
      Last    : Ada.Streams.Stream_Element_Offset := 0;
      Outcome : Hostkit.Descriptors.Transfer_Outcome;
   begin
      loop
         Outcome := Hostkit.Descriptors.Write (Item, Bytes, Last);
         exit when Outcome /= Hostkit.Descriptors.Transfer_Interrupted;
      end loop;
      return (if Outcome = Hostkit.Descriptors.Transfer_Ok then Integer (Last) else Failed);
   end Write;

   function Close_Succeeded (Item : in out Hostkit.Descriptors.Descriptor) return Boolean is
     (Hostkit.Descriptors.Close (Item));
end Ada_Quality.Descriptor_IO;
