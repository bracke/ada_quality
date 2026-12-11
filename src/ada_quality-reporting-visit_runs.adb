separate (Ada_Quality.Reporting)
procedure Visit_Runs
  (Item : Session; Project_Id : Natural := 0; Descending : Boolean := False;
   Process : not null access procedure (Run : Run_Record))
is
   procedure Visit_Positions (Positions : History_Position_Vectors.Vector) is
   begin
      if Descending then
         for Index in reverse Positions.First_Index .. Positions.Last_Index loop
            Process (Item.All_Runs (Positions (Index)));
         end loop;
      else
         for Position of Positions loop Process (Item.All_Runs (Position)); end loop;
      end if;
   end Visit_Positions;
begin
   Require_Open (Item);
   if Project_Id > 0 then
      if Item.Project_Runs.Contains (Project_Id) then
         Visit_Positions (Item.Project_Runs.Element (Project_Id));
      end if;
   elsif Descending then
      for Index in reverse Item.All_Runs.First_Index .. Item.All_Runs.Last_Index loop
         if not Item.All_Runs (Index).Candidate_Source then Process (Item.All_Runs (Index)); end if;
      end loop;
   else
      for Run_Item of Item.All_Runs loop
         if not Run_Item.Candidate_Source then Process (Run_Item); end if;
      end loop;
   end if;
end Visit_Runs;
