with Ada.Strings.Unbounded;
with Ada_Quality.Temporary_Directories;
with Project_Tools.Files;
with Ada_Quality.Candidate_Sources;

--  Symlink-safe isolated staging for projects and recursive local dependencies.
package Ada_Quality.Workspaces is
   --  Symlink-safe isolated staging for projects and recursive local dependencies.
   Workspace_Error : exception;
   --  Raised when safe project staging cannot be completed.

   type Workspace is limited private;
   --  Isolated staged project tree and its private scratch directory.

   procedure Prepare (Item : in out Workspace; Source : String; Identity : String);
   --  Copy a project and recursive local pins into a symlink-safe private workspace.
   --  @param Item Workspace to initialize.
   --  @param Source Project root to stage.
   --  @param Identity Human-readable invocation identity used only as a name prefix.

   procedure Prepare_Build (Item : in out Workspace; Reference : Workspace; Identity : String);
   --  Build from a private registered snapshot. Share regular dependency files only between
   --  the two private trees, keeping lock files and the assessed project independent.
   --  @param Item Disposable build workspace.
   --  @param Reference Verified private input tree retained for final validation.
   --  @param Identity Invocation label.
   procedure Prepare_Candidate
     (Item : in out Workspace; Value : Candidate_Sources.View; Identity : String);
   --  Stage immutable candidate files with local pins resolved in their registered project context.
   --  @param Item Workspace to initialize.
   --  @param Value Validated native source subject.
   --  @param Identity Invocation identity used only as a name prefix.

   procedure Remove_Test_Tree (Item : Workspace);
   --  Discard test outputs before restoring the independent baseline.
   --  @param Item Active workspace containing the staged project.

   procedure Cleanup (Item : in out Workspace);
   --  Remove the private staged tree.
   --  @param Item Workspace to clean; inactive values are accepted.

   function Path (Item : Workspace) return String;
   --  Return the staged project root.
   --  @param Item Active workspace.
   --  @return Absolute staged project path.

   function Scratch_Path (Item : Workspace; Name : String) return String;
   --  Construct a scratch path beside the staged project inside the private directory.
   --  @param Item Active workspace.
   --  @param Name Relative scratch name.
   --  @return Absolute scratch path.

   function Is_Active (Item : Workspace) return Boolean;
   --  Test whether the workspace owns a staged tree.
   --  @param Item Workspace to inspect.
   --  @return True while Item is active.

   function Source_Closure
     (Source : String; Candidate : Candidate_Sources.View := Candidate_Sources.No_Candidate)
      return Project_Tools.Files.Path_List;
   --  Inspect the same bounded local-pin graph used by staging, without copying project files.
   --  @param Source Existing canonical project root.
   --  @param Candidate Optional immutable overlay; dependency paths retain their registered context.
   --  @return Unique original crate roots, including Source, in traversal order.

private
   type Workspace is limited record
      Root    : Ada.Strings.Unbounded.Unbounded_String;
      Scratch : Ada_Quality.Temporary_Directories.Temporary_Directory;
   end record;
end Ada_Quality.Workspaces;
