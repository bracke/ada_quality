separate (Ada_Quality.JSON_Assessments)
function Render (Item : Assessment; Pretty : Boolean := False) return String is
      Doc  : Document;
      Root : constant Node := Doc.New_Object;
   begin
      if Item.Scope /= Ada_Quality.Assessment_Operations.Registered_Source then
         raise Constraint_Error with "registered assessment JSON cannot erase candidate scope";
      end if;
      Populate_Assessment (Doc, Root, Item);
      Doc.Set_Root (Root);
      return Serialize (Doc, Pretty);
   end Render;
