with Ada.Strings.Unbounded;
with CryptoLib.Hashes;
with Ada_Quality.Candidate_Hashes;

package body Ada_Quality.Reporting.Candidates is
   use Ada.Strings.Unbounded;
   use type O.Manifest_Digest;
   use type O.Request_Digest;
   use type Ada_Quality.History.Incompatibility;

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

   function Metadata (Value : Run_Record) return Ada_Quality.History_Data.History_Item is
     (Id => Value.Id, Project_Id => Value.Project_Id, Status => To_Unbounded_String ("completed"),
      Summary => Null_Unbounded_String, Source_Fingerprint => Value.Source_Id,
      Policy_Fingerprint => Value.Policy_Id, Toolchain_Fingerprint => Value.Toolchain_Id);

   function Compare
     (Item : Session; Baseline_Id, Candidate_Run : Positive; Native_Identity : String;
      Manifest : O.Manifest_Digest; Request : O.Request_Digest) return Comparison_Report
   is
      Subject : constant Assessment_Record := Read (Item, Candidate_Run, Native_Identity, Manifest);
      Baseline : constant Run_Record := Read_Assessment (Item, Baseline_Id).Run;
      Current : Run_Record renames Subject.Evidence.Run;
      Older : Ada_Quality.History.Finding_Index;
      Result : Comparison_Report;
      Hash : CryptoLib.Hashes.SHA256_Context;

      procedure Add (Text : String) is
      begin
         Ada_Quality.Candidate_Hashes.Frame (Hash, Text);
      end Add;

      procedure Add_Rows (Rows : Ada_Quality.History_Data.Detail_Vectors.Vector) is
      begin
         Add (Rows.Length'Image);
         for Row of Rows loop
            Add (Row.Id'Image); Add (Row.Run_Id'Image); Add (To_String (Row.Kind));
            Add (To_String (Row.State)); Add (To_String (Row.Summary));
         end loop;
      end Add_Rows;

      procedure Add_Run (Run : Run_Record) is
         Group : Detail_Group renames Item.Details.Constant_Reference (Run.Id);
      begin
         Add (Run.Id'Image); Add (Run.Project_Id'Image); Add (Run.State'Image); Add (Run.Format'Image);
         Add (To_String (Run.Source_Id)); Add (To_String (Run.Policy_Id)); Add (To_String (Run.Toolchain_Id));
         Add (Image (Run.Started_At)); Add (Image (Run.Finished_At)); Add (Run.Candidate_Source'Image);
         Add_Rows (Group.Results); Add_Rows (Group.Measurements); Add_Rows (Group.Findings); Add_Rows (Group.Events);
         Add (Group.Executions.Length'Image);
         for Execution of Group.Executions loop
            Add (Execution.Id'Image); Add (Execution.Run_Id'Image); Add (To_String (Execution.Tool));
            Add (To_String (Execution.Command)); Add (Execution.Status'Image); Add (Execution.Exit_Code'Image);
            Add (To_String (Execution.Output_Digest)); Add (Execution.Output_Bytes'Image);
            Add (Execution.Truncated'Image);
         end loop;
      end Add_Run;
   begin
      if Baseline.Candidate_Source or else Baseline.Project_Id /= Current.Project_Id
        or else Baseline_Id >= Candidate_Run or else not O.Is_Present (Request) or else Subject.Digest /= Request
      then
         raise Reporting_Error with "candidate comparison does not match the exact registered baseline and request";
      end if;
      CryptoLib.Hashes.Initialize_SHA256 (Hash);
      Add ("ada-quality-candidate-comparison-v1"); Add (Database_Identity (Item));
      Add (Native_Identity); Add (O.Image (Manifest)); Add (O.Image (Request));
      Add_Run (Baseline); Add_Run (Current);
      Result.Present := True;
      Result.Request := Request;
      Result.Verdict :=
        (Project_Id => Current.Project_Id,
         Selection => (Status => Ada_Quality.History.No_Compatible_Baseline,
                       Baseline_Id => Baseline_Id, Current_Id => Candidate_Run, Policy_Changed => False),
         Changes => <>);
      if Ada_Quality.History.Compatible (Metadata (Baseline), Metadata (Current)) then
         Result.Verdict.Selection.Status := Ada_Quality.History.Comparison_Available;
         for Run of History_Items (Item, Current.Project_Id) loop
            exit when Run.Id >= Baseline_Id;
            if Ada_Quality.History.Compatible (Run, Metadata (Current)) then
               Ada_Quality.History.Include_Findings (Older, Item.Details.Constant_Reference (Run.Id).Findings);
               Add_Run (Item.All_Runs (Item.Run_Index.Element (Run.Id)));
            end if;
         end loop;
         declare
            Before : Detail_Group renames Item.Details.Constant_Reference (Baseline_Id);
            After : Detail_Group renames Item.Details.Constant_Reference (Candidate_Run);
         begin
            Result.Verdict.Changes := Ada_Quality.History.Compare
              (Metadata (Baseline), Metadata (Current), Before.Results, After.Results,
               Before.Measurements, After.Measurements, Before.Findings, After.Findings, Older);
         end;
      elsif Ada_Quality.History.Incompatibility_Of (Metadata (Baseline), Metadata (Current)) =
        Ada_Quality.History.Toolchain_Changed
      then
         Result.Verdict.Selection.Status := Ada_Quality.History.Toolchain_Changed;
      end if;
      Add (Result.Verdict.Selection.Status'Image); Add (Result.Verdict.Changes.Length'Image);
      for Change of Result.Verdict.Changes loop
         Add (Change.Indicator'Image); Add (Change.Kind'Image); Add (To_String (Change.Before));
         Add (To_String (Change.After));
      end loop;
      Result.Digest := To_Unbounded_String (Ada_Quality.Candidate_Hashes.Finish (Hash));
      return Result;
   end Compare;

   procedure Require_Present (Value : Comparison_Report) is
   begin
      if not Value.Present then raise Reporting_Error with "candidate comparison report is absent"; end if;
   end Require_Present;

   function Conclusion (Value : Comparison_Report) return Project_Comparison is
   begin
      Require_Present (Value);
      return Value.Verdict;
   end Conclusion;

   function Original_Request (Value : Comparison_Report) return O.Request_Digest is
   begin
      Require_Present (Value);
      return Value.Request;
   end Original_Request;

   function Identity (Value : Comparison_Report) return String is
   begin
      Require_Present (Value);
      return To_String (Value.Digest);
   end Identity;
end Ada_Quality.Reporting.Candidates;
