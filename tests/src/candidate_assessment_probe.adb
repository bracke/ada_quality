with Ada.Command_Line;
with Ada.Text_IO;
with Ada_Quality.Assessment_Operations;
with Ada_Quality.Candidate_Sources;
with Ada_Quality.Workspaces;

--  Read-only integration probe for an actual qualified native candidate; no model or policy is simulated.
procedure Candidate_Assessment_Probe is
   package C renames Ada_Quality.Candidate_Sources;
   Stage : Ada_Quality.Workspaces.Workspace;
begin
   if Ada.Command_Line.Argument_Count /= 3 then
      raise Constraint_Error with "expected registered root, native candidate identity and qualified runner";
   end if;
   declare
      Source : constant C.View := C.Resolve
        (Ada.Command_Line.Argument (1), Ada.Command_Line.Argument (2), Ada.Command_Line.Argument (3));
   begin
      Ada_Quality.Workspaces.Prepare_Candidate (Stage, Source, "qualified-native-integration");
      C.Verify_Staged (Source, Ada_Quality.Workspaces.Path (Stage));
      if not C.Is_Current (Source) then
         raise Constraint_Error with "candidate changed during integration probe";
      end if;
      Ada.Text_IO.Put_Line ("native_candidate=" & C.Identity (Source));
      Ada.Text_IO.Put_Line ("aq_manifest_sha256=" & Ada_Quality.Assessment_Operations.Image (C.Manifest (Source)));
      Ada.Text_IO.Put_Line ("aq_source_fingerprint=" & C.Fingerprint (Source));
      Ada.Text_IO.Put_Line ("native_producer_sha256=" & C.Producer_Fingerprint (Source));
   end;
   Ada_Quality.Workspaces.Cleanup (Stage);
exception
   when others =>
      Ada_Quality.Workspaces.Cleanup (Stage);
      raise;
end Candidate_Assessment_Probe;
