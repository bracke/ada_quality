with Ada.Strings.Unbounded;

package body Ada_Quality.Reporting.Candidates is
   use Ada.Strings.Unbounded;
   use type O.Manifest_Digest;

   function Runs (Item : Session; Project_Id : Natural := 0) return Run_Vectors.Vector is
      Result : Run_Vectors.Vector;
   begin
      if not Is_Open (Item) then raise Reporting_Error with "reporting snapshot is closed"; end if;
      for Run of Item.All_Runs loop
         if Run.Candidate_Source and then (Project_Id = 0 or else Run.Project_Id = Project_Id) then
            Result.Append (Run);
         end if;
      end loop;
      return Result;
   end Runs;

   function Read
     (Item : Session; Run_Id : Positive; Native_Identity : String; Manifest : O.Manifest_Digest)
      return Assessment_Record
   is
   begin
      if not Is_Open (Item) then
         raise Reporting_Error with "reporting snapshot is closed";
      elsif not Item.Candidate_Requests.Contains (Run_Id) then
         raise Reporting_Error with "run has no candidate request";
      end if;
      declare
         Request : constant O.Assessment_Request := Item.Candidate_Requests.Element (Run_Id);
      begin
         if To_String (Request.Scope_Identity) /= Native_Identity or else
           not O.Is_Present (Manifest) or else Request.Candidate_Manifest /= Manifest
         then
            raise Reporting_Error with "candidate identity or manifest does not match the requested subject";
         end if;
         return (Request => Request, Digest => O.Digest (Request), Evidence => Read_Assessment (Item, Run_Id));
      end;
   end Read;
end Ada_Quality.Reporting.Candidates;
