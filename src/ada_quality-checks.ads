with Ada_Quality.Policy;
with Ada_Quality.Execution;
with Ada_Quality.Types;
with Ada_Quality.Workspaces;
with Ada_Quality.Candidate_Sources;
with Project_Tools.Files;
with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

--  Native and external quality measurements for one isolated project assessment.
package Ada_Quality.Checks is
   type Waiver_Status is (Waiver_Active, Waiver_Unused, Waiver_Expired, Waiver_Invalid);
   type Waiver_Audit_Item is record
      Rule          : Ada.Strings.Unbounded.Unbounded_String;
      Target        : Ada.Strings.Unbounded.Unbounded_String;
      Owner         : Ada.Strings.Unbounded.Unbounded_String;
      Expires       : Ada.Strings.Unbounded.Unbounded_String;
      Justification : Ada.Strings.Unbounded.Unbounded_String;
      Relative_Path : Ada.Strings.Unbounded.Unbounded_String;
      Line          : Positive := 1;
      Status        : Waiver_Status := Waiver_Invalid;
      Expiring      : Boolean := False;
   end record;
   package Waiver_Audit_Vectors is new Ada.Containers.Vectors
     (Index_Type => Positive, Element_Type => Waiver_Audit_Item);

   --  Native and external measurements for an isolated project assessment.
   type Source_Analysis is record
      File_Count          : Natural := 0;
      Production_Files    : Natural := 0;
      Test_Files          : Natural := 0;
      Generated_Files     : Natural := 0;
      Spec_Count          : Natural := 0;
      Lines               : Natural := 0;
      Long_Lines          : Natural := 0;
      Hygiene_Errors      : Natural := 0;
      Naming_Errors       : Natural := 0;
      Oversized_Files     : Natural := 0;
      Undocumented_Specs  : Natural := 0;
      Broad_Handlers      : Natural := 0;
      Maximum_Complexity  : Natural := 0;
      Complexity_Violations : Natural := 0;
      Review_Waivers      : Natural := 0;
      Secret_Matches      : Natural := 0;
      Unsafe_Processes    : Natural := 0;
      Test_Registrations  : Natural := 0;
      Findings            : Ada_Quality.Types.Finding_Vectors.Vector;
   end record;
   --  Aggregate native source metrics collected during one bounded traversal.
   --  @field File_Count Number of ordinary project files traversed.
   --  @field Production_Files Number of production Ada source files.
   --  @field Test_Files Number of test Ada source files.
   --  @field Generated_Files Number of recognized generated files.
   --  @field Spec_Count Number of production Ada specifications.
   --  @field Lines Total physical lines across analyzed source files.
   --  @field Long_Lines Lines exceeding the configured width.
   --  @field Hygiene_Errors Tabs and trailing-whitespace findings.
   --  @field Naming_Errors Ada unit/file naming mismatches.
   --  @field Oversized_Files Files exceeding the configured line limit.
   --  @field Undocumented_Specs Public specifications without package documentation.
   --  @field Broad_Handlers Broad exception handlers lacking an audited-boundary marker.
   --  @field Maximum_Complexity Highest measured subprogram decision complexity.
   --  @field Complexity_Violations Over-limit subprogram maxima without a matching structured waiver.
   --  @field Review_Waivers Valid structured SRC-03/SRC-06 waivers retained as findings.
   --  @field Secret_Matches Possible embedded credential assignments.
   --  @field Unsafe_Processes Possible shell-based process execution patterns.
   --  @field Test_Registrations Registered test routines found in test sources.
   --  @field Findings Structured source findings produced during traversal.

   type Metadata_Evidence_Status is
     (Metadata_Matches, Metadata_Mismatch, Metadata_Missing, Metadata_Unsupported);
   --  Native release-metadata evidence classification.

   type Proof_Applicability_Status is
     (Proof_Not_Applicable, Proof_Blocked, Proof_Ready);
   --  Applicability of proof execution after source and project-file discovery.

   type Dependency_Evidence_Status is
     (Dependency_Consistent, Dependency_Inconsistent, Dependency_Unavailable);
   --  Consistency of declared direct dependencies and the solved Alire lock state.

   function Assess
     (Project_Id : Natural;
      Root       : String;
      Policy     : Ada_Quality.Policy.Quality_Policy;
      Coverage_Evidence_Enabled : Boolean := True) return Ada_Quality.Types.Assessment;
   --  Execute all applicable native and external checks for one project.
   --  @param Project_Id Persistent project identity.
   --  @param Root Canonical project root.
   --  @param Policy Validated policy controlling limits and gates.
   --  @param Coverage_Evidence_Enabled False only for fail-closed coverage-driver self-assessment.
   --  @return Complete in-memory assessment ready for atomic publication.

   function Assess_Snapshot
     (Project_Id : Natural; Reference : aliased Workspaces.Workspace; Registered : String;
      Policy : Ada_Quality.Policy.Quality_Policy)
      return Ada_Quality.Types.Assessment;
   --  Measure a verified reference tree, keeping Git checks and project identity at the registered path.
   --  @param Project_Id Persistent project identity.
   --  @param Reference Private snapshot containing the solved dependency closure.
   --  @param Registered Original project path.
   --  @param Policy Validated assessment policy.
   --  @return Assessment of the captured source and dependencies.
   function Assess_Candidate
     (Project_Id : Natural; Source : Candidate_Sources.View;
      Policy : Ada_Quality.Policy.Quality_Policy) return Ada_Quality.Types.Assessment;
   --  Run the same measurement engine on immutable source with the registered project's effective policy.
   --  @param Project_Id Authoritative registered project identity.
   --  @param Source Independently resolved immutable native source subject.
   --  @param Policy Trusted effective policy inherited from the registered project.
   --  @return Candidate-scoped measurements; this result cannot become registered project evidence.

   function Source_Fingerprint (Root : String) return String;
   --  Hash the bounded, sorted project inventory while excluding generated build evidence.
   --  @param Root Canonical project root.
   --  @return Stable hexadecimal source fingerprint.

   function Project_State_Fingerprint (Root : String) return String;
   --  Hash source state and conventional generated artifact directories.
   --  @param Root Canonical project root.
   --  @return Stable source and artifact fingerprint for determinism comparisons.

   function Toolchain_Fingerprint (Output : String) return String;
   --  Derive a stable compiler identity from `gnatls --version` output.
   --  Alire setup diagnostics and line-ending differences are ignored; the
   --  normalized GNATLS version banner is the complete identity input.
   --  @param Output Complete combined output of the toolchain query.
   --  @return A lowercase hexadecimal fingerprint, or empty when no GNATLS
   --  version banner is present.

   function Current_Toolchain_Fingerprint (Root : String) return String;
   --  Query the project's selected Alire/GNAT toolchain and return its stable identity.

   function Warning_Gate_Project (Path : String; Index : Positive) return String;
   --  Build the BLD-03 project while preserving target-specific compiler switches.
   --  @param Path Absolute path to the assessed project file.
   --  @param Index Positive suffix of the generated warning project.
   --  @return GPR text for the warning build.

   function Named_Project_File
     (Root, Name : String; Files : Project_Tools.Files.Path_List) return String;
   --  Find Name in the filtered source inventory, preferring a root-level match.
   --  @param Root Canonical project root.
   --  @param Name Project filename including its extension.
   --  @param Files Source project files eligible for staging.
   --  @return The matching path or an empty string when absent.

   function Test_Project_File (Root : String) return String;
   --  Locate the project file of a project's AUnit tests crate from Root/tests/alire.toml.
   --  @param Root Canonical project root.
   --  @return The manifest's first existing `project-files` entry, or Root/tests/`<name>.gpr` for the tests crate's
   --  `name`; an empty string when the tests crate has no manifest.

   function Test_Suite_Executable (Root : String) return String;
   --  Locate the AUnit suite executable of a project's tests crate from Root/tests/alire.toml.
   --  @param Root Canonical project root.
   --  @return Root/tests/bin/ followed by the manifest's first `executables` entry, or by the tests crate's `name`;
   --  an empty string when the tests crate has no manifest.

   function Dedicated_Proof_Projects (Root : String) return Project_Tools.Files.Path_List;
   --  List dedicated `spark*.gpr` and `*_spark.gpr` files directly in Root. These name only the SPARK
   --  units to prove. PRF-01 proves these instead of the main project when there are any.
   --  @param Root Canonical project root.
   --  @return Project file paths in name order, or an empty list when none are present.

   function Declares_SPARK (Root : String) return Boolean;
   --  Determine whether any project source declares `SPARK_Mode` outside comments and strings.
   --  @param Root Canonical project root.
   --  @return True when proof checks are applicable.

   function Classify_Proof_Applicability
     (SPARK_Declared, Project_Available : Boolean) return Proof_Applicability_Status;
   --  Distinguish no proof obligation from an applicable obligation lacking a usable project file.

   function License_Evidence
     (Root, Manifest_Text : String) return Metadata_Evidence_Status;
   --  Compare the Alire SPDX declaration with the repository LICENSE or LICENSE.md contents.

   function Valid_Release_Manifest (Manifest_Text : String) return Boolean;
   --  Validate the canonical Alire release-manifest fields used by REL-03.

   function Dependency_Consistency
     (Manifest_Text, Lock_Text : String) return Dependency_Evidence_Status;
   --  Reconcile direct `[[depends-on]]` requirements with the solved Alire lock state.

   function Analyze_Source
     (Root   : String;
      Policy : Ada_Quality.Policy.Quality_Policy) return Source_Analysis;
   --  Perform the bounded native source traversal and policy analysis.
   --  @param Root Canonical project root.
   --  @param Policy Validated source limits.
   --  @return Aggregate metrics and findings.

   function Audit_Waivers
     (Root   : String;
      Policy : Ada_Quality.Policy.Quality_Policy) return Waiver_Audit_Vectors.Vector;
   --  Inventory every structured waiver marker, including unused, expired, and malformed markers.

   function Analyze_Changed_Sources
     (Root    : String;
      Changed : Project_Tools.Files.Path_List;
      Policy  : Ada_Quality.Policy.Quality_Policy) return Source_Analysis;
   --  Apply the same native source rules to an explicit project-relative
   --  source set, without traversing unrelated project sources. Paths are
   --  normalized, deduplicated and confined beneath Root before reading.
   --  @param Root Canonical project root.
   --  @param Changed Project-relative ordinary .ads and .adb files.
   --  @param Policy Validated source limits.
   --  @return Aggregate metrics and findings for exactly Changed.
   --  @exception Constraint_Error A path is invalid, missing, linked, outside
   --    Root, generated configuration, or not an Ada source.

   function Inspected_Output_Result
     (Indicator       : Ada_Quality.Types.Indicator_Id;
      Run             : Ada_Quality.Execution.Run_Result;
      Requirement_Met : Boolean;
      Success          : String;
      Violation        : String) return Ada_Quality.Types.Indicator_Result;
   --  Evaluate a tool result whose captured diagnostics are part of the requirement evidence.
   --  @param Indicator Indicator being evaluated.
   --  @param Run Completed external-tool execution and bounded captured output.
   --  @param Requirement_Met Whether the complete captured diagnostics satisfy the requirement.
   --  @param Success Summary used when the complete diagnostics pass.
   --  @param Violation Summary used when complete diagnostics violate the requirement.
   --  @return Blocked evidence when output is truncated, otherwise the normal tool/requirement result.

   function Documentation_Warning_Count (Output : String; Owned : String := "") return Natural;
   --  Count GNATdoc's declaration-level "entity ... is not documented" diagnostics.
   --  @param Output Complete combined GNATdoc output.
   --  @param Owned Line-feed delimited file names (with a leading line feed) of the assessed project's public
   --  specifications, as Public_Specifications returns them; diagnostics about other files are not counted.
   --  Empty counts every diagnostic.
   --  @return Number of diagnostics specifically reporting undocumented entities.

   function Has_Documentation_Warning (Output : String; Owned : String := "") return Boolean;
   --  Report whether GNATdoc emitted any warning about the assessed project.
   --  @param Output Complete combined GNATdoc output.
   --  @param Owned File names as for Documentation_Warning_Count; a warning naming no source file always counts.
   --  @return True when a warning names an owned file or no file.

   function Public_Specifications (Root : String) return String;
   --  List the project's own public specifications: production specs that are neither private library units
   --  nor descendants of one, so dependencies and private hierarchies are outside DOC-01 and DOC-02.
   --  @param Root Project root directory.
   --  @return Lowercase simple file names, each followed by a line feed, after one leading line feed.
end Ada_Quality.Checks;
