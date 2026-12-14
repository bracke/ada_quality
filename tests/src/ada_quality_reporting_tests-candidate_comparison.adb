separate (Ada_Quality_Reporting_Tests)
procedure Candidate_Comparison is
   package C renames Reporting.Candidates;
   package O renames Ada_Quality.Assessment_Operations;
   package Ops renames Storage.Operations;
   use type O.Request_Digest;
   use type Ada_Quality.History.Regression_Kind;
   Directory : constant String := Fixture ("candidate-comparison");
   Path : constant String := Directory & "/quality.db";
   Session : Reporting.Session;
   Project, Baseline, Clean, Regressed, Other_Policy, Other_Toolchain, Incomplete : Positive;
   Candidate_Id : constant String := [1 .. 64 => 'a'];
   Manifest : O.Manifest_Digest;
   Empty_Manifest : O.Manifest_Digest;
   Wrong_Manifest : O.Manifest_Digest;
   Empty_Request : O.Request_Digest;
   Clean_Request, Regressed_Request, Policy_Request, Toolchain_Request, Incomplete_Request : O.Assessment_Request;

   function Add_Candidate
     (Label : String; Value : Assessment; Request : out O.Assessment_Request; Complete : Boolean := True)
      return Positive
   is
      Store : Storage.Store;
      Worker : O.Worker_Id;
      State : Ops.Snapshot;
      Proposed : Assessment := Value;
   begin
      Storage.Open (Store, Path, Create_If_Missing => False);
      Assert (O.Parse_Operation_Id ("candidate-comparison:" & Label, Request.Operation), "candidate operation");
      Assert (O.Parse_Worker_Id ("comparison-worker", Worker), "candidate worker");
      Request.Database_Identity := To_Unbounded_String (Ops.Database_Identity (Store));
      Request.Project := O.Project_Id (Project);
      Request.Project_Path := Reporting.Project (Session, Project).Path;
      Request.Scope := O.Candidate_Source;
      Request.Scope_Identity := To_Unbounded_String (Candidate_Id);
      Request.Candidate_Manifest := Manifest;
      Request.Source_Fingerprint := To_Unbounded_String ("candidate-" & Label);
      Request.Policy_Fingerprint := Proposed.Policy_Fingerprint;
      Request.Toolchain_Fingerprint := Proposed.Toolchain_Fingerprint;
      Request.Dependency_Fingerprint := To_Unbounded_String ("dependencies");
      Request.Profile_Fingerprint := To_Unbounded_String ("profile");
      Request.Attempt_Identity := To_Unbounded_String (Label);
      State := Ops.Prepare_Candidate (Store, Request);
      if Complete then
         State := Ops.Claim (Store, Request.Operation, Worker);
         Proposed.Id := State.Run_Id;
         Proposed.Project_Path := Request.Project_Path;
         Proposed.Scope := Request.Scope;
         Proposed.Scope_Identity := Request.Scope_Identity;
         Proposed.Candidate_Manifest := Request.Candidate_Manifest;
         Proposed.Source_Fingerprint := Request.Source_Fingerprint;
         State := Ops.Publish (Store, Request.Operation, Worker, State.Fence, Proposed);
      end if;
      Storage.Close (Store);
      return Positive (State.Run_Id);
   end Add_Candidate;

   procedure Refuses
     (Base, Current : Positive; Id : String; Expected_Manifest : O.Manifest_Digest;
      Expected_Request : O.Request_Digest)
   is
      Rejected : Boolean := False;
   begin
      begin
         declare
            Report : constant C.Comparison_Report :=
              C.Compare (Session, Base, Current, Id, Expected_Manifest, Expected_Request);
            pragma Unreferenced (Report);
         begin
            null;
         end;
      exception
         when Reporting.Reporting_Error => Rejected := True;
      end;
      Assert (Rejected, "candidate comparison accepted absent, substituted or out-of-scope evidence");
   end Refuses;

   procedure Check_Absent_Report is
      Empty : C.Comparison_Report;
      Rejected : Boolean := False;
   begin
      begin
         declare
            Value : constant String := C.Identity (Empty);
            pragma Unreferenced (Value);
         begin null; end;
      exception
         when Reporting.Reporting_Error => Rejected := True;
      end;
      Assert (Rejected, "absent comparison returned an evidence identity");
      Rejected := False;
      begin
         declare
            Value : constant Reporting.Project_Comparison := C.Conclusion (Empty);
            pragma Unreferenced (Value);
         begin null; end;
      exception
         when Reporting.Reporting_Error => Rejected := True;
      end;
      Assert (Rejected, "absent comparison returned a conclusion");
      Rejected := False;
      begin
         declare
            Value : constant O.Request_Digest := C.Original_Request (Empty);
            pragma Unreferenced (Value);
         begin null; end;
      exception
         when Reporting.Reporting_Error => Rejected := True;
      end;
      Assert (Rejected, "absent comparison returned a request binding");
   end Check_Absent_Report;

   procedure Prepare is
      Changed : Assessment := Sample (Project);
   begin
      Reporting.Open (Session, Path);
      Assert (O.Parse_Manifest_Digest ([1 .. 64 => 'b'], Manifest), "candidate manifest");
      Assert (O.Parse_Manifest_Digest ([1 .. 64 => 'c'], Wrong_Manifest), "different candidate manifest");
      Clean := Add_Candidate ("clean", Sample (Project), Clean_Request);
      for Item of Changed.Results loop
         if Item.Indicator = DOC_01 then Item.Compliance := Violation; end if;
      end loop;
      Regressed := Add_Candidate ("regressed", Changed, Regressed_Request);
      Changed := Sample (Project, "another-policy");
      Other_Policy := Add_Candidate ("policy", Changed, Policy_Request);
      Changed := Sample (Project);
      Changed.Toolchain_Fingerprint := To_Unbounded_String ("another-toolchain");
      Other_Toolchain := Add_Candidate ("toolchain", Changed, Toolchain_Request);
      Incomplete := Add_Candidate ("unfinished", Sample (Project), Incomplete_Request, Complete => False);
      Reporting.Close (Session);
   end Prepare;

   procedure Check_Clean is
      Report : constant C.Comparison_Report :=
        C.Compare (Session, Baseline, Clean, Candidate_Id, Manifest, O.Digest (Clean_Request));
      Verdict : constant Reporting.Project_Comparison := C.Conclusion (Report);
      Again : constant C.Comparison_Report :=
        C.Compare (Session, Baseline, Clean, Candidate_Id, Manifest, O.Digest (Clean_Request));
   begin
      Assert (Verdict.Selection.Status = Ada_Quality.History.Comparison_Available
              and then Verdict.Selection.Baseline_Id = Baseline and then Verdict.Selection.Current_Id = Clean
              and then Verdict.Changes.Is_Empty, "clean exact candidate comparison did not remain comparable");
      Assert (C.Identity (Report)'Length = 64 and then C.Identity (Again) = C.Identity (Report)
              and then C.Original_Request (Report) = O.Digest (Clean_Request),
              "candidate comparison did not retain immutable request or replay identity");
   end Check_Clean;

   procedure Check_Regression is
      Report : constant C.Comparison_Report :=
        C.Compare (Session, Baseline, Regressed, Candidate_Id, Manifest, O.Digest (Regressed_Request));
      Verdict : constant Reporting.Project_Comparison := C.Conclusion (Report);
   begin
      Assert (Verdict.Changes.Length = 1 and then Verdict.Changes.First_Element.Indicator = DOC_01,
              "candidate comparison did not reuse the owner regression engine");
   end Check_Regression;

   procedure Check_Refusals is
   begin
      Refuses (Baseline, Clean, "wrong-candidate", Manifest, O.Digest (Clean_Request));
      Refuses (Baseline, Clean, Candidate_Id, Empty_Manifest, O.Digest (Clean_Request));
      Refuses (Baseline, Clean, Candidate_Id, Wrong_Manifest, O.Digest (Clean_Request));
      Refuses (Baseline, Clean, Candidate_Id, Manifest, Empty_Request);
      Refuses (Baseline, Clean, Candidate_Id, Manifest, O.Digest (Regressed_Request));
      Refuses (Incomplete + 100, Clean, Candidate_Id, Manifest, O.Digest (Clean_Request));
      Refuses (Clean, Regressed, Candidate_Id, Manifest, O.Digest (Regressed_Request));
      Refuses (Baseline, Baseline, Candidate_Id, Manifest, O.Digest (Clean_Request));
      Refuses (Baseline, Incomplete, Candidate_Id, Manifest, O.Digest (Incomplete_Request));
      Refuses (Baseline, Incomplete + 100, Candidate_Id, Manifest, O.Digest (Clean_Request));
   end Check_Refusals;

   procedure Check_Incompatible is
   begin
      for Current in Other_Policy .. Other_Toolchain loop
         declare
            Request : constant O.Assessment_Request :=
              (if Current = Other_Policy then Policy_Request else Toolchain_Request);
            Report : constant C.Comparison_Report :=
              C.Compare (Session, Baseline, Current, Candidate_Id, Manifest, O.Digest (Request));
         begin
            Assert (C.Conclusion (Report).Selection.Status /= Ada_Quality.History.Comparison_Available,
                    "incompatible policy/toolchain candidate acquired a passing comparison");
         end;
      end loop;
   end Check_Incompatible;

   procedure Check_Isolation is
   begin
      Assert (Reporting.Runs (Session, Project).Length = 1 and then Reporting.History_Items (Session).Length = 1,
              "candidate comparisons leaked candidate runs into registered history");
      begin
         declare
            Forbidden : constant Reporting.Project_Comparison :=
              Reporting.Compare_Assessments (Session, Baseline, Clean);
            pragma Unreferenced (Forbidden);
         begin
            Assert (False, "registered comparison started accepting candidate evidence");
         end;
      exception
         when Reporting.Reporting_Error => null;
      end;
   end Check_Isolation;

   procedure Check_Ownership is
      Store : Storage.Store;
      Other_Project, Other_Baseline, Current : Positive;
      Request : O.Assessment_Request;
   begin
      Storage.Open (Store, Path, Create_If_Missing => False);
      Other_Project := Registry.Add_Project (Store, Make_Crate (Directory & "/beta", "beta"));
      Storage.Close (Store);
      Other_Baseline := Publish (Path, Sample (Other_Project));
      Reporting.Open (Session, Path);
      Current := Add_Candidate ("ownership", Sample (Project), Request);
      Assert (Other_Baseline < Current, "ownership refusal also relied on reversed ordering");
      Refuses (Other_Baseline, Current, Candidate_Id, Manifest, O.Digest (Request));
      Reporting.Close (Session);
   end Check_Ownership;

   procedure Check_Reintroduced is
      Older, Resolved, Current, Later : Positive;
      Cleaned : Assessment := Sample (Project);
      Request : O.Assessment_Request;
   begin
      Older := Publish (Path, Sample (Project));
      for Item of Cleaned.Results loop
         if Item.Indicator = SRC_01 then
            Item.Findings.Clear;
            Item.Compliance := Pass;
            Item.Measurement := (Kind => Integer_Value, Integer_Data => 0);
         end if;
      end loop;
      Resolved := Publish (Path, Cleaned);
      Reporting.Open (Session, Path);
      Current := Add_Candidate ("reintroduced", Sample (Project), Request);
      Reporting.Close (Session);
      Later := Publish (Path, Sample (Project));
      Reporting.Open (Session, Path);
      declare
         Report : constant C.Comparison_Report :=
           C.Compare (Session, Resolved, Current, Candidate_Id, Manifest, O.Digest (Request));
         Verdict : constant Reporting.Project_Comparison := C.Conclusion (Report);
         Found : Boolean := False;
      begin
         for Change of Verdict.Changes loop
            if Change.Kind = Ada_Quality.History.Reintroduced_Finding then Found := True; end if;
         end loop;
         Assert (Older < Resolved and then Resolved < Current and then Current < Later
                 and then Found and then Verdict.Selection.Baseline_Id = Resolved,
                 "candidate comparison lost older registered findings or substituted a later baseline");
      end;
      Reporting.Close (Session);
   end Check_Reintroduced;
begin
   Check_Absent_Report;
   Fresh (Directory);
   Project := Seed (Directory, Path);
   Baseline := Publish (Path, Sample (Project));
   Prepare;
   declare
      Before : constant File_States := Capture (Directory);
   begin
      Reporting.Open (Session, Path);
      Check_Clean;
      Check_Regression;
      Check_Refusals;
      Check_Incompatible;
      Check_Isolation;
      Reporting.Close (Session);
      Assert (Same (Before, Capture (Directory)), "candidate comparison changed database files or timestamps");
   end;
   Refuses (Baseline, Clean, Candidate_Id, Manifest, O.Digest (Clean_Request));
   Check_Ownership;
   Check_Reintroduced;
end Candidate_Comparison;
