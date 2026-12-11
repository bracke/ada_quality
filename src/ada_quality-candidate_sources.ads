with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Ada_Quality.Assessment_Operations;

--  Validated immutable source subjects supplied by the native candidate owner.
package Ada_Quality.Candidate_Sources is
   --  An immutable subject resolved through the declared native-candidate-v1 CLI.
   Incompatible_Candidate : exception;
   --  Required native evidence is unavailable, unsupported, changed or outside its registered project.

   type View is private;
   --  A complete native descriptor with a separate AQ manifest identity binding its resolved source path.

   No_Candidate : constant View;
   --  Absent subject for registered-source assessment and staging.

   function Resolve (Registered_Root, Candidate_Id, Runner : String) return View;
   --  Resolve and rehash a candidate through the supported native read-only API.
   --  @param Registered_Root Exact canonical registered project root.
   --  @param Candidate_Id Native candidate SHA-256 identity.
   --  @param Runner Explicit qualified model_runner executable.
   --  @return Validated current native execution and complete immutable source manifest.

   function Identity (Value : View) return String;
   --  Return the immutable native candidate identity.
   --  @param Value Resolved source subject.
   --  @return Native SHA-256 identity, empty for an absent view.
   function Source_Path (Value : View) return String;
   --  Return the owner-resolved immutable source root.
   --  @param Value Resolved source subject.
   --  @return Canonical source root, empty for an absent view.
   function Registered_Path (Value : View) return String;
   --  Return the authoritative registry context used to resolve relative dependencies.
   --  @param Value Resolved source subject.
   --  @return Exact registered root.
   function Manifest (Value : View) return Assessment_Operations.Manifest_Digest;
   --  Return AQ's length-framed descriptor digest, including the resolved source root.
   --  @param Value Resolved source subject.
   --  @return Digest in the ada-quality-native-candidate-manifest-v1 domain.
   function Fingerprint (Value : View) return String;
   --  Return the independently measured AQ source fingerprint.
   --  @param Value Resolved source subject.
   --  @return Opaque AQ source identity, distinct from native fingerprints and SHA-256 identities.
   function Producer_Fingerprint (Value : View) return String;
   --  Return the exact executable and native capability binding.
   --  @param Value Resolved source subject.
   --  @return Length-framed SHA-256 producer identity.
   function Is_Current (Value : View) return Boolean;
   --  Repeat native resolution, source hashing and executable binding checks.
   --  @param Value Original immutable source subject.
   --  @return False when any required evidence differs or cannot be obtained.

   procedure Copy_Into (Value : View; Target : String);
   --  Copy only declared files into an empty private staging root, then verify every copied byte and mode.
   --  @param Value Resolved immutable source subject.
   --  @param Target Empty directory outside the registered project and immutable export.
   procedure Verify_Staged (Value : View; Target : String; Before_Tools : Boolean := True);
   --  Verify staged source; after tools, AQ's declared generated inputs may be regenerated.
   --  @param Value Original source subject.
   --  @param Target Private staged project.
   --  @param Before_Tools Verify every native file before any tool can execute.

private
   use Ada.Strings.Unbounded;
   type File_Entry is record
      Path, Digest : Unbounded_String;
      Bytes, Executable : Natural := 0;
   end record;
   package File_Vectors is new Ada.Containers.Vectors (Positive, File_Entry);
   package Text_Vectors is new Ada.Containers.Vectors (Positive, Unbounded_String);
   type View is record
      Present : Boolean := False;
      Registered, Source, Runner, Native_Id, Source_Print, Producer_Print : Unbounded_String;
      Native_Metadata : Text_Vectors.Vector;
      Files : File_Vectors.Vector;
      Manifest_Id : Assessment_Operations.Manifest_Digest;
   end record;
   No_Candidate : constant View := (others => <>);
end Ada_Quality.Candidate_Sources;
